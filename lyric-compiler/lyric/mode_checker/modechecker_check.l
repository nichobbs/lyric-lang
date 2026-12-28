//! modechecker_check.l — call-graph and structural checks.
//! Mirrors compiler/src/Lyric.Verifier/ModeCheck.fs.
package Lyric.ModeChecker

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.ContractElaborator

// ─────────────────────────────────────────────────────────────────────────────
// §1. Public types.
// ─────────────────────────────────────────────────────────────────────────────
// Metadata the mode checker needs about each locally declared callee.
pub record CalleeInfo {
  name: String
  level: VerificationLevel
  isPure: Bool
  // How many arguments a call of it may pass: `paramCount` at most, and at
  // least `paramCount` less the parameters with a default.
  paramCount: Int
  requiredCount: Int
  // The parameters' names and which have a default, for pairing a call's
  // arguments with them (`Lyric.Parser.callDefaultsFilled`).
  paramNames: List[String]
  hasDefault: List[Bool]
  // Simplified cross-package import metadata (replaces Imports.ImportedPackage
  // for the self-hosted pipeline; only the name and level string are needed).
}

/// A call, from a `@proof_required` function, to a function whose contract a proof takes as given: an
/// `@axiom` function, whose body is never proved.  `callee` is the name as the call writes it, qualified
/// by its package when it is another package's.
pub record AxiomCall {
  caller: String
  callee: String
  span: Span
}

/// An `unsafe { }` block in a `@proof_required` function: the assertions in it are assumed, not proved, for the
/// code after it (D1545).
pub record UnsafeUse {
  function: String
  span: Span
}

/// A public function of an imported package as its interface records it (docs/70 §10.3): its own
/// verification level (the package's, or `axiom`) and whether it is `@pure`.
pub record ImportedFnMeta {
  name: String
  level: String
  pure: Bool
}

pub record ImportedMeta {
  name: String
  level: String
  /// The package's public functions, when its interface is known (`perFunction`): V0002 is then decided
  /// per callee, not by the package's level (docs/70 §10.3, D1182).
  functions: List[ImportedFnMeta] = newList()
  perFunction: Bool = false
  /// The functions a selector imports (`import P.{f, g as h}`), as `"local\treal"`, so a bare call names
  /// its callee.
  selected: List[String] = newList()
  // Result returned by the public entry points.
}

pub record ModeCheckResult {
  level: VerificationLevel
  diagnostics: List[Diagnostic]
  axiomCalls: List[AxiomCall] = newList()
  unsafeBlocks: List[UnsafeUse] = newList()
  // ─────────────────────────────────────────────────────────────────────────────
  // §2. Callee table construction.
  // ─────────────────────────────────────────────────────────────────────────────
  // Build a Map<name, CalleeInfo> from the file's local function declarations.
}

pub func calleeTableOfFile(fileLevel: in VerificationLevel, file: in SourceFile): Map[String, List[CalleeInfo]] {
  // A name may be declared more than once: overloads of different arity,
  // or — in a file no type check has rejected yet — two of one arity (#8341).
  val m: Map[String, List[CalleeInfo]] = newMap()
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(fn) -> {
        var required = 0
        val names: List[String] = newList()
        val defaults: List[Bool] = newList()
        for p in fn.params {
          names.add(p.name)
          defaults.add(isSome(p.dflt))
          if not isSome(p.dflt) {
            required = required + 1
          }
        }
        val info = CalleeInfo(
          name = fn.name,
          level = levelOfFunction(fileLevel, fn),
          isPure = isFuncPure(fn),
          paramCount = fn.params.count,
          requiredCount = required,
          paramNames = names,
          hasDefault = defaults
        )
        match mapGet(m, fn.name) {
          case Some(infos) -> infos.add(info)
          case None -> {
            val infos: List[CalleeInfo] = newList()
            infos.add(info)
            m.add(fn.name, infos)
          }
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  m
}

/// The declarations of `infos` (one name's, in this file) a call writing
/// `args` may reach: every one the call fits (`callDefaultsFilled`: each
/// parameter it leaves out has a default, each named argument names one).
/// The type checker binds the call to one of them by the rule of D210 (a
/// call supplying every parameter first, then the fewest defaults filled),
/// but only after the argument types have ruled declarations out, which this
/// check cannot see; it takes each declaration the call fits as reachable
/// (the conservative choice).  Two of the same arity (a duplicate the type
/// checker rejects, T0001) are both returned; none when no declaration takes
/// the call.  A declaration in another file of the package is not seen here:
/// the build's mode check, which `lyric prove` runs first, checks the merged
/// package.
pub func calleeCandidates(infos: in List[CalleeInfo], args: in List[CallArg]): List[CalleeInfo] {
  val fitting: List[CalleeInfo] = newList()
  for info in infos {
    if callDefaultsFilled(info.paramNames, info.hasDefault, 0, args) >= 0 {
      fitting.add(info)
    }
  }
  fitting
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. AST walker — V0002/V0003 (call-graph and unsafe-block checks).
// ─────────────────────────────────────────────────────────────────────────────
// Context threaded through the expression/block walkers.
record WalkCtx {
  fnName: String
  fnLevel: VerificationLevel
  callees: Map[String, List[CalleeInfo]]
  imports: List[ImportedMeta]
  // cross-package callee resolution
  diag: List[Diagnostic]
  axiomCalls: List[AxiomCall]
}

// Record that the function being walked calls the `@axiom` function `callee`, once per pair.
func noteAxiomCall(ctx: in WalkCtx, callee: in String, span: in Span): Unit {
  for c in ctx.axiomCalls {
    if c.caller == ctx.fnName and c.callee == callee {
      return
    }
  }
  ctx.axiomCalls.add(AxiomCall(caller = ctx.fnName, callee = callee, span = span))
}

// Check a single resolved callee against the V0002 call-graph rule.
func checkCallee(ctx: in WalkCtx, calleeName: in String, args: in List[CallArg], span: in Span): Unit {
  match mapGet(ctx.callees, calleeName) {
    case None -> {
      checkSelectedImport(ctx, calleeName, span)
    }
    // not a function of the file: one a selector imported from a package known by its interface
    case Some(infos) -> {
      // Every declaration the call may reach must be admissible; a call no
      // declaration takes is the type checker's to report.
      var admissible = true
      var shown = VLRuntimeChecked
      for info in calleeCandidates(infos, args) {
        if vlIsAxiom(info.level) {
          noteAxiomCall(ctx, calleeName, span)
        }
        if not (vlDominates(info.level, ctx.fnLevel) or info.isPure) and admissible {
          admissible = false
          shown = info.level
        }
      }
      if not admissible {
        ctx.diag.add(
          errorDiagnostic(
            "V0002",
            "proof-required function '" + ctx.fnName + "' may not call '" + calleeName + "' (" + vlDisplay(shown) +
              "); upgrade callee, mark @pure, or shift caller to @runtime_checked",
            span
          )
        )
      }
    }
  }
}

// Extract a dotted name from a chain of EMember/EPath nodes.
// "Ext" → "Ext", EMember(EPath("Ext"),"Lib") → "Ext.Lib", etc.
// Returns "" if the expression is not a simple package-style path chain.
func extractQualifiedName(e: in Expr): String {
  match e.kind {
    case EPath(path) -> {
      if path.segments.count == 1 {
        return path.segments[0]
      }
      ""
    }
    case EMember(recv, memberName) -> {
      val prefix = extractQualifiedName(recv)
      if prefix == "" {
        return ""
      }
      prefix + "." + memberName
    }
    case _ -> ""
  }
}

// Check a cross-package call whose receiver package name is `pkgName` against
// the V0002 rule.  Uses the imported package's level as a proxy for the callee
// since we don't carry per-function metadata from the import.
// If the package level doesn't dominate the caller's level, V0002 fires.
func checkCrossPackageCallee(ctx: in WalkCtx, pkgName: in String, fnName: in String, span: in Span): Unit {
  var ji = 0
  while ji < ctx.imports.count {
    if ctx.imports[ji].name == pkgName {
      if ctx.imports[ji].perFunction {
        checkImportedFunction(ctx, ctx.imports[ji], pkgName, fnName, span)
        return
      }
      val pkgLevel = levelStringToMode(ctx.imports[ji].level)
      if vlIsAxiom(pkgLevel) {
        noteAxiomCall(ctx, pkgName + "." + fnName, span)
      }
      val admissible = vlDominates(pkgLevel, ctx.fnLevel)
      if not admissible {
        ctx.diag.add(
          errorDiagnostic(
            "V0002",
            "proof-required function '" + ctx.fnName + "' calls into " + vlDisplay(pkgLevel) + " package '" + pkgName +
              "'; upgrade callee package or shift caller to @runtime_checked",
            span
          )
        )
      }
      return
      // stop after first matching import (imports are unique after parsing)
    }
    ji = ji + 1
  }
}

// A call of the public function `fnName` of a package known by its interface: every function of that name
// (an overload set) must be admissible for the caller, as a local callee is (`vlDominates` or `@pure`).  A
// name the interface does not list is the type checker's to report.
func checkImportedFunction(
  ctx: in WalkCtx, meta: in ImportedMeta, shownPkg: in String, fnName: in String, span: in Span
): Unit {
  for f in meta.functions {
    if f.name == fnName {
      val level = levelStringToMode(f.level)
      if vlIsAxiom(level) {
        noteAxiomCall(ctx, shownPkg + "." + fnName, span)
      }
      if not (vlDominates(level, ctx.fnLevel) or f.pure) {
        ctx.diag.add(
          errorDiagnostic(
            "V0002",
            "proof-required function '" + ctx.fnName + "' may not call '" + shownPkg + "." + fnName + "' (" + vlDisplay(level) +
              "); upgrade the callee, mark it @axiom or @pure, or shift the caller to @runtime_checked",
            span
          )
        )
        return
      }
    }
  }
}

func tabIndex(s: in String): Int {
  var i = 0
  while i < s.length {
    if s.substring(i, 1) == "\t" {
      return i
    }
    i = i + 1
  }
  -1
}

// A bare call of a function a selector imported from a package known by its interface.
func checkSelectedImport(ctx: in WalkCtx, calleeName: in String, span: in Span): Unit {
  for meta in ctx.imports {
    if meta.perFunction {
      for sel in meta.selected {
        val tab = tabIndex(sel)
        val local = if tab >= 0 { sel.substring(0, tab) } else { sel }
        if local == calleeName {
          val real = if tab >= 0 { sel.substring(tab + 1, sel.length - tab - 1) } else { sel }
          checkImportedFunction(ctx, meta, meta.name, real, span)
        }
      }
    }
  }
}

// Walk an expression collecting V0002/V0003 diagnostics.
// Matches the depth-first traversal of ModeCheck.fs collectCalls.
func walkExprCalls(ctx: in WalkCtx, e: in Expr): Unit {
  match e.kind {
    case EAwait(inner) -> {
      ctx.diag.add(errorDiagnostic("V0002", "await not admitted in proof-required function '" + ctx.fnName + "'", e.span))
      walkExprCalls(ctx, inner)
    }
    case EYield(inner) -> {
      ctx.diag.add(
        errorDiagnostic(
          "V0002",
          "yield not admitted in proof-required function '" + ctx.fnName + "': async generators are not in the VC fragment",
          e.span
        )
      )
      walkExprCalls(ctx, inner)
    }
    case ESpawn(inner) -> {
      ctx.diag.add(errorDiagnostic("V0002", "spawn not admitted in proof-required function '" + ctx.fnName + "'", e.span))
      walkExprCalls(ctx, inner)
    }
    case ECall(fn, args) -> {
      match fn.kind {
        case EPath(path) -> {
          if path.segments.count == 1 {
            checkCallee(ctx, path.segments[0], args, e.span)
          } else if path.segments.count > 1 {
            // A qualified name (`Pkg.f`, as the passes before the mode check leave a resolved call): the package is
            // every segment but the last.
            val pkgSegs: List[String] = newList()
            var pi = 0
            while pi < path.segments.count - 1 {
              pkgSegs.add(path.segments[pi])
              pi = pi + 1
            }
            checkCrossPackageCallee(ctx, joinSegments(pkgSegs), path.segments[path.segments.count - 1], e.span)
          }
        }
        case EMember(recv, memberName) -> {
          // Qualified call like Pkg.someFunc() or Ext.Lib.someFunc() —
          // extract receiver package name; a package known by its interface is checked per callee,
          // any other by its package level.
          val pkgName = extractQualifiedName(recv)
          if pkgName != "" {
            checkCrossPackageCallee(ctx, pkgName, memberName, e.span)
          }
        }
        case _ -> {
        }
      }
      walkExprCalls(ctx, fn)
      var ai = 0
      while ai < args.count {
        match args[ai] {
          case CANamed(_, v, _) -> walkExprCalls(ctx, v)
          case CAPositional(v) -> walkExprCalls(ctx, v)
        }
        ai = ai + 1
      }
    }
    case EUnsafe(blk) -> {
      match ctx.fnLevel {
        case VLProofRequiredUnsafe -> {
        }
        case _ -> {
          ctx.diag.add(
            errorDiagnostic("V0003", "unsafe block requires @proof_required(unsafe_blocks_allowed) on the package", e.span)
          )
        }
      }
      walkBlockCalls(ctx, blk)
    }
    case EParen(inner) -> walkExprCalls(ctx, inner)
    case ETry(inner) -> walkExprCalls(ctx, inner)
    case EOld(inner) -> walkExprCalls(ctx, inner)
    case EPropagate(inner) -> walkExprCalls(ctx, inner)
    case ETuple(exprs) -> {
      var i = 0
      while i < exprs.count {
        walkExprCalls(ctx, exprs[i])
        i = i + 1
      }
    }
    case EList(exprs) -> {
      var i = 0
      while i < exprs.count {
        walkExprCalls(ctx, exprs[i])
        i = i + 1
      }
    }
    case EIf(cond, thenBranch, elseOpt, _) -> {
      walkExprCalls(ctx, cond)
      walkEobCalls(ctx, thenBranch)
      match elseOpt {
        case Some(eb) -> walkEobCalls(ctx, eb)
        case None -> {
        }
      }
    }
    case EMatch(scrutinee, arms) -> {
      walkExprCalls(ctx, scrutinee)
      var ai = 0
      while ai < arms.count {
        val arm = arms[ai]
        walkEobCalls(ctx, arm.body)
        match arm.guard {
          case Some(g) -> walkExprCalls(ctx, g)
          case None -> {
          }
        }
        ai = ai + 1
      }
    }
    case EForall(_, whereOpt, body, _) -> {
      walkExprCalls(ctx, body)
      match whereOpt {
        case Some(w) -> walkExprCalls(ctx, w)
        case None -> {
        }
      }
    }
    case EExists(_, whereOpt, body, _) -> {
      walkExprCalls(ctx, body)
      match whereOpt {
        case Some(w) -> walkExprCalls(ctx, w)
        case None -> {
        }
      }
    }
    case ETypeApp(fn, _) -> walkExprCalls(ctx, fn)
    case EIndex(recv, indices) -> {
      walkExprCalls(ctx, recv)
      var ii = 0
      while ii < indices.count {
        walkExprCalls(ctx, indices[ii])
        ii = ii + 1
      }
    }
    case EMember(recv, _) -> walkExprCalls(ctx, recv)
    case EPrefix(_, x) -> walkExprCalls(ctx, x)
    case EBinop(_, l, r) -> {
      walkExprCalls(ctx, l)
      walkExprCalls(ctx, r)
    }
    case EAssign(t, _, v) -> {
      walkExprCalls(ctx, t)
      walkExprCalls(ctx, v)
    }
    case EBlock(blk) -> walkBlockCalls(ctx, blk)
    case ELambda(_, body) -> walkBlockCalls(ctx, body)
    case EInterpolated(segs) -> {
      var si = 0
      while si < segs.count {
        match segs[si] {
          case ISExpr(x) -> walkExprCalls(ctx, x)
          case ISText(_, _) -> {
          }
        }
        si = si + 1
      }
    }
    case ERange(bound) -> {
      match bound {
        case RBClosed(lo, hi) -> {
          walkExprCalls(ctx, lo)
          walkExprCalls(ctx, hi)
        }
        case RBHalfOpen(lo, hi, _) -> {
          walkExprCalls(ctx, lo)
          walkExprCalls(ctx, hi)
        }
        case RBLowerOpen(hi) -> walkExprCalls(ctx, hi)
        case RBUpperOpen(lo) -> walkExprCalls(ctx, lo)
      }
    }
    case ELiteral(_) -> {
    }
    case EPath(_) -> {
    }
    case ESelf -> {
    }
    case EResult -> {
    }
    case EError -> {
    }
  }
}

func walkEobCalls(ctx: in WalkCtx, eob: in ExprOrBlock): Unit {
  match eob {
    case EOBExpr(e) -> walkExprCalls(ctx, e)
    case EOBBlock(blk) -> walkBlockCalls(ctx, blk)
  }
}

func walkBlockCalls(ctx: in WalkCtx, blk: in Block): Unit {
  var i = 0
  while i < blk.statements.count {
    match blk.statements[i].kind {
      case SLocal(binding) -> {
        match binding {
          case LBVal(_, _, init) -> walkExprCalls(ctx, init)
          case LBLet(_, _, init) -> walkExprCalls(ctx, init)
          case LBVar(_, _, initOpt) -> {
            match initOpt {
              case Some(init) -> walkExprCalls(ctx, init)
              case None -> {
              }
            }
          }
        }
      }
      case SAssign(t, _, v) -> {
        walkExprCalls(ctx, t)
        walkExprCalls(ctx, v)
      }
      case SReturn(valOpt) -> {
        match valOpt {
          case Some(v) -> walkExprCalls(ctx, v)
          case None -> {
          }
        }
      }
      case SThrow(x) -> walkExprCalls(ctx, x)
      case STry(body, catches, finally_) -> {
        walkBlockCalls(ctx, body)
        var ci = 0
        while ci < catches.count {
          walkBlockCalls(ctx, catches[ci].body)
          ci = ci + 1
        }
        match finally_ {
          case None -> {
          }
          case Some(fb) -> walkBlockCalls(ctx, fb)
        }
      }
      case SDefer(body) -> walkBlockCalls(ctx, body)
      case SScope(_, body) -> walkBlockCalls(ctx, body)
      case SFor(_, _, iter, body) -> {
        walkExprCalls(ctx, iter)
        walkBlockCalls(ctx, body)
      }
      case SWhile(_, cond, body) -> {
        walkExprCalls(ctx, cond)
        walkBlockCalls(ctx, body)
      }
      case SLoop(_, body) -> walkBlockCalls(ctx, body)
      case SExpr(x) -> walkExprCalls(ctx, x)
      case SInvariant(x) -> walkExprCalls(ctx, x)
      case SRule(l, r) -> {
        walkExprCalls(ctx, l)
        walkExprCalls(ctx, r)
      }
      case SBreak(_) -> {
      }
      case SContinue(_) -> {
      }
      case SItem(_) -> {
      }
    }
    i = i + 1
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §4. Check a single function (V0002/V0003/V0005).
// ─────────────────────────────────────────────────────────────────────────────
// V0005: walk a block looking for loops without `SInvariant` in their body.
func checkLoopInvariants(diag: in List[Diagnostic], fnName: in String, blk: in Block): Unit {
  var i = 0
  while i < blk.statements.count {
    val st = blk.statements[i]
    match st.kind {
      case SFor(_, _, _, body) -> {
        if not bodyHasInvariant(body) {
          diag.add(
            errorDiagnostic("V0005", "loop in proof-required function '" + fnName + "' lacks an invariant: clause", st.span)
          )
        }
        checkLoopInvariants(diag, fnName, body)
      }
      case SWhile(_, _, body) -> {
        if not bodyHasInvariant(body) {
          diag.add(
            errorDiagnostic("V0005", "loop in proof-required function '" + fnName + "' lacks an invariant: clause", st.span)
          )
        }
        checkLoopInvariants(diag, fnName, body)
      }
      case SLoop(_, body) -> {
        if not bodyHasInvariant(body) {
          diag.add(
            errorDiagnostic("V0005", "loop in proof-required function '" + fnName + "' lacks an invariant: clause", st.span)
          )
        }
        checkLoopInvariants(diag, fnName, body)
      }
      case STry(body, catches, finally_) -> {
        checkLoopInvariants(diag, fnName, body)
        var ci = 0
        while ci < catches.count {
          checkLoopInvariants(diag, fnName, catches[ci].body)
          ci = ci + 1
        }
        match finally_ {
          case None -> {
          }
          case Some(fb) -> checkLoopInvariants(diag, fnName, fb)
        }
      }
      case SDefer(body) -> checkLoopInvariants(diag, fnName, body)
      case SScope(_, body) -> checkLoopInvariants(diag, fnName, body)
      case _ -> {
      }
    }
    i = i + 1
  }
}

func bodyHasInvariant(body: in Block): Bool {
  var i = 0
  while i < body.statements.count {
    match body.statements[i].kind {
      case SInvariant(_) -> {
        return true
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  false
}

// Check one function for V0002/V0003/V0005.
// Only called when fnLevel is proof-required.
func checkFunctionCalls(
  fileLevel: in VerificationLevel,
  callees: in Map[String, List[CalleeInfo]],
  imports: in List[ImportedMeta],
  diag: in List[Diagnostic],
  axiomCalls: in List[AxiomCall],
  fn: in FunctionDecl,
): Unit {
  val fnLevel = levelOfFunction(fileLevel, fn)
  if not vlIsProofRequired(fnLevel) {
    return
  }

  val ctx = WalkCtx(
    fnName = fn.name,
    fnLevel = fnLevel,
    callees = callees,
    imports = imports,
    diag = diag,
    axiomCalls = axiomCalls
  )

  match fn.body {
    case None -> {
    }
    case Some(body) -> {
      match body {
        case FBExpr(e) -> walkExprCalls(ctx, e)
        case FBBlock(blk) -> {
          // Walk top-level statement expressions (matching F# checkFunction).
          var i = 0
          while i < blk.statements.count {
            val st = blk.statements[i]
            match st.kind {
              case SExpr(e) -> walkExprCalls(ctx, e)
              case SAssign(t, _, v) -> {
                walkExprCalls(ctx, t)
                walkExprCalls(ctx, v)
              }
              case SReturn(valOpt) -> {
                match valOpt {
                  case Some(v) -> walkExprCalls(ctx, v)
                  case None -> {
                  }
                }
              }
              case SThrow(x) -> walkExprCalls(ctx, x)
              case SLocal(binding) -> {
                match binding {
                  case LBVal(_, _, init) -> walkExprCalls(ctx, init)
                  case LBLet(_, _, init) -> walkExprCalls(ctx, init)
                  case LBVar(_, _, initOpt) -> {
                    match initOpt {
                      case Some(init) -> walkExprCalls(ctx, init)
                      case None -> {
                      }
                    }
                  }
                }
              }
              case _ -> {
              }
            }
            i = i + 1
          }
          checkLoopInvariants(diag, fn.name, blk)
        }
      }
    }
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §5. V0004 — @axiom function must not have a body.
// ─────────────────────────────────────────────────────────────────────────────
func checkAxiomBodies(fileLevel: in VerificationLevel, file: in SourceFile, diag: in List[Diagnostic]): Unit {
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(fn) -> {
        val fnLevel = levelOfFunction(fileLevel, fn)
        match fnLevel {
          case VLAxiom -> {
            match fn.body {
              case Some(_) -> {
                diag.add(errorDiagnostic("V0004", "@axiom function '" + fn.name + "' must not have a body", fn.span))
              }
              case None -> {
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
}

// ─────────────────────────────────────────────────────────────────────────────
// §6. V0006 — quantifier binders must have bounded domains.
// ─────────────────────────────────────────────────────────────────────────────
func isUnboundedDomain(te: in TypeExpr): Bool {
  match te.kind {
    case TRef(path) -> {
      if path.segments.count == 1 {
        val nm = path.segments[0]
        nm == "Int" or nm == "Long" or nm == "Nat" or nm == "Float" or nm == "Double" or nm == "String" or nm == "UInt" or
          nm == "ULong"
      } else {
        false
      }
    }
    case TRefined(_, _) -> false
    // range subtype: bounded
    case TGenericApp(_, _) -> false
    case TArray(_, _) -> false
    case TSlice(_) -> false
    case _ -> false
  }
}

func walkExprQuantifiers(fileLevel: in VerificationLevel, diag: in List[Diagnostic], e: in Expr): Unit {
  match e.kind {
    case EForall(binders, whereOpt, body, _) -> {
      var bi = 0
      while bi < binders.count {
        val b = binders[bi]
        if isUnboundedDomain(b.ty) {
          diag.add(
            errorDiagnostic(
              "V0006",
              "quantifier binder '" + b.name +
                "' has unbounded domain in proof-required code; constrain to a slice, set, range subtype, or finite enum",
              b.span
            )
          )
        }
        bi = bi + 1
      }
      walkExprQuantifiers(fileLevel, diag, body)
      match whereOpt {
        case Some(w) -> walkExprQuantifiers(fileLevel, diag, w)
        case None -> {
        }
      }
    }
    case EExists(binders, whereOpt, body, _) -> {
      var bi = 0
      while bi < binders.count {
        val b = binders[bi]
        if isUnboundedDomain(b.ty) {
          diag.add(
            errorDiagnostic(
              "V0006",
              "quantifier binder '" + b.name +
                "' has unbounded domain in proof-required code; constrain to a slice, set, range subtype, or finite enum",
              b.span
            )
          )
        }
        bi = bi + 1
      }
      walkExprQuantifiers(fileLevel, diag, body)
      match whereOpt {
        case Some(w) -> walkExprQuantifiers(fileLevel, diag, w)
        case None -> {
        }
      }
    }
    case EParen(inner) -> walkExprQuantifiers(fileLevel, diag, inner)
    case EOld(inner) -> walkExprQuantifiers(fileLevel, diag, inner)
    case ETry(inner) -> walkExprQuantifiers(fileLevel, diag, inner)
    case EAwait(inner) -> walkExprQuantifiers(fileLevel, diag, inner)
    case EYield(inner) -> walkExprQuantifiers(fileLevel, diag, inner)
    case ESpawn(inner) -> walkExprQuantifiers(fileLevel, diag, inner)
    case EPropagate(inner) -> walkExprQuantifiers(fileLevel, diag, inner)
    case ETuple(exprs) -> walkExprQList(fileLevel, diag, exprs)
    case EList(exprs) -> walkExprQList(fileLevel, diag, exprs)
    case EIf(cond, thenBranch, elseOpt, _) -> {
      walkExprQuantifiers(fileLevel, diag, cond)
      walkEobQuantifiers(fileLevel, diag, thenBranch)
      match elseOpt {
        case Some(eb) -> walkEobQuantifiers(fileLevel, diag, eb)
        case None -> {
        }
      }
    }
    case EMatch(scrutinee, arms) -> {
      walkExprQuantifiers(fileLevel, diag, scrutinee)
      var ai = 0
      while ai < arms.count {
        val arm = arms[ai]
        walkEobQuantifiers(fileLevel, diag, arm.body)
        match arm.guard {
          case Some(g) -> walkExprQuantifiers(fileLevel, diag, g)
          case None -> {
          }
        }
        ai = ai + 1
      }
    }
    case ECall(fn, args) -> {
      walkExprQuantifiers(fileLevel, diag, fn)
      var ai = 0
      while ai < args.count {
        match args[ai] {
          case CANamed(_, v, _) -> walkExprQuantifiers(fileLevel, diag, v)
          case CAPositional(v) -> walkExprQuantifiers(fileLevel, diag, v)
        }
        ai = ai + 1
      }
    }
    case ETypeApp(fn, _) -> walkExprQuantifiers(fileLevel, diag, fn)
    case EIndex(recv, indices) -> {
      walkExprQuantifiers(fileLevel, diag, recv)
      walkExprQList(fileLevel, diag, indices)
    }
    case EMember(recv, _) -> walkExprQuantifiers(fileLevel, diag, recv)
    case EPrefix(_, x) -> walkExprQuantifiers(fileLevel, diag, x)
    case EBinop(_, l, r) -> {
      walkExprQuantifiers(fileLevel, diag, l)
      walkExprQuantifiers(fileLevel, diag, r)
    }
    case EAssign(t, _, v) -> {
      walkExprQuantifiers(fileLevel, diag, t)
      walkExprQuantifiers(fileLevel, diag, v)
    }
    case EBlock(blk) -> walkBlockQuantifiers(fileLevel, diag, blk)
    case EUnsafe(blk) -> walkBlockQuantifiers(fileLevel, diag, blk)
    case ELambda(_, body) -> walkBlockQuantifiers(fileLevel, diag, body)
    case _ -> {
    }
  }
}

func walkExprQList(fileLevel: in VerificationLevel, diag: in List[Diagnostic], exprs: in List[Expr]): Unit {
  var i = 0
  while i < exprs.count {
    walkExprQuantifiers(fileLevel, diag, exprs[i])
    i = i + 1
  }
}

func walkEobQuantifiers(fileLevel: in VerificationLevel, diag: in List[Diagnostic], eob: in ExprOrBlock): Unit {
  match eob {
    case EOBExpr(e) -> walkExprQuantifiers(fileLevel, diag, e)
    case EOBBlock(blk) -> walkBlockQuantifiers(fileLevel, diag, blk)
  }
}

func walkBlockQuantifiers(fileLevel: in VerificationLevel, diag: in List[Diagnostic], blk: in Block): Unit {
  var i = 0
  while i < blk.statements.count {
    val st = blk.statements[i]
    match st.kind {
      case SExpr(x) -> walkExprQuantifiers(fileLevel, diag, x)
      case SAssign(t, _, v) -> {
        walkExprQuantifiers(fileLevel, diag, t)
        walkExprQuantifiers(fileLevel, diag, v)
      }
      case SReturn(valOpt) -> {
        match valOpt {
          case Some(v) -> walkExprQuantifiers(fileLevel, diag, v)
          case None -> {
          }
        }
      }
      case SThrow(x) -> walkExprQuantifiers(fileLevel, diag, x)
      case SLocal(binding) -> {
        match binding {
          case LBVal(_, _, init) -> walkExprQuantifiers(fileLevel, diag, init)
          case LBLet(_, _, init) -> walkExprQuantifiers(fileLevel, diag, init)
          case LBVar(_, _, initOpt) -> {
            match initOpt {
              case Some(init) -> walkExprQuantifiers(fileLevel, diag, init)
              case None -> {
              }
            }
          }
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

func checkQuantifierDomains(fileLevel: in VerificationLevel, file: in SourceFile, diag: in List[Diagnostic]): Unit {
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(fn) -> {
        val fnLevel = levelOfFunction(fileLevel, fn)
        if vlIsProofRequired(fnLevel) {
          var ci = 0
          while ci < fn.contracts.count {
            match fn.contracts[ci] {
              case CCRequires(expr, _) -> walkExprQuantifiers(fileLevel, diag, expr)
              case CCEnsures(expr, _) -> walkExprQuantifiers(fileLevel, diag, expr)
              case CCWhen(expr, _) -> walkExprQuantifiers(fileLevel, diag, expr)
              case CCDecreases(expr, _) -> walkExprQuantifiers(fileLevel, diag, expr)
              case CCRaises(_, _) -> {
              }
            }
            ci = ci + 1
          }
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §7. The `unsafe { }` blocks of proof-required code: each is a site where the author assumes facts (#10258).
// ─────────────────────────────────────────────────────────────────────────────
func walkExprUnsafeSites(uses: in List[Span], e: in Expr): Unit {
  match e.kind {
    case ECall(callee, args) -> {
      walkExprUnsafeSites(uses, callee)
      var ai = 0
      while ai < args.count {
        match args[ai] {
          case CANamed(_, v, _) -> walkExprUnsafeSites(uses, v)
          case CAPositional(v) -> walkExprUnsafeSites(uses, v)
        }
        ai = ai + 1
      }
    }
    case EUnsafe(blk) -> {
      // The block is itself a site where the author assumes facts without proof: what its assertions state is
      // assumed for the code after it (docs/15 section 4.1).
      uses.add(e.span)
      walkBlockUnsafeSites(uses, blk)
    }
    case EBlock(blk) -> walkBlockUnsafeSites(uses, blk)
    case EParen(inner) -> walkExprUnsafeSites(uses, inner)
    case EOld(inner) -> walkExprUnsafeSites(uses, inner)
    case ETry(inner) -> walkExprUnsafeSites(uses, inner)
    case EAwait(inner) -> walkExprUnsafeSites(uses, inner)
    case EYield(inner) -> walkExprUnsafeSites(uses, inner)
    case ESpawn(inner) -> walkExprUnsafeSites(uses, inner)
    case EPropagate(inner) -> walkExprUnsafeSites(uses, inner)
    case ETuple(exprs) -> {
      var i = 0
      while i < exprs.count {
        walkExprUnsafeSites(uses, exprs[i])
        i = i + 1
      }
    }
    case EList(exprs) -> {
      var i = 0
      while i < exprs.count {
        walkExprUnsafeSites(uses, exprs[i])
        i = i + 1
      }
    }
    case EIf(cond, thenBranch, elseOpt, _) -> {
      walkExprUnsafeSites(uses, cond)
      walkEobUnsafeSites(uses, thenBranch)
      match elseOpt {
        case Some(eb) -> walkEobUnsafeSites(uses, eb)
        case None -> {
        }
      }
    }
    case EMatch(scrutinee, arms) -> {
      walkExprUnsafeSites(uses, scrutinee)
      var ai = 0
      while ai < arms.count {
        val arm = arms[ai]
        walkEobUnsafeSites(uses, arm.body)
        match arm.guard {
          case Some(g) -> walkExprUnsafeSites(uses, g)
          case None -> {
          }
        }
        ai = ai + 1
      }
    }
    case EForall(_, whereOpt, body, _) -> {
      walkExprUnsafeSites(uses, body)
      match whereOpt {
        case Some(w) -> walkExprUnsafeSites(uses, w)
        case None -> {
        }
      }
    }
    case EExists(_, whereOpt, body, _) -> {
      walkExprUnsafeSites(uses, body)
      match whereOpt {
        case Some(w) -> walkExprUnsafeSites(uses, w)
        case None -> {
        }
      }
    }
    case ETypeApp(fn, _) -> walkExprUnsafeSites(uses, fn)
    case EIndex(recv, indices) -> {
      walkExprUnsafeSites(uses, recv)
      var ii = 0
      while ii < indices.count {
        walkExprUnsafeSites(uses, indices[ii])
        ii = ii + 1
      }
    }
    case EMember(recv, _) -> walkExprUnsafeSites(uses, recv)
    case EPrefix(_, x) -> walkExprUnsafeSites(uses, x)
    case EBinop(_, l, r) -> {
      walkExprUnsafeSites(uses, l)
      walkExprUnsafeSites(uses, r)
    }
    case EAssign(t, _, v) -> {
      walkExprUnsafeSites(uses, t)
      walkExprUnsafeSites(uses, v)
    }
    case ELambda(_, body) -> walkBlockUnsafeSites(uses, body)
    case EInterpolated(segs) -> {
      var si = 0
      while si < segs.count {
        match segs[si] {
          case ISExpr(x) -> walkExprUnsafeSites(uses, x)
          case ISText(_, _) -> {
          }
        }
        si = si + 1
      }
    }
    case ERange(bound) -> {
      match bound {
        case RBClosed(lo, hi) -> {
          walkExprUnsafeSites(uses, lo)
          walkExprUnsafeSites(uses, hi)
        }
        case RBHalfOpen(lo, hi, _) -> {
          walkExprUnsafeSites(uses, lo)
          walkExprUnsafeSites(uses, hi)
        }
        case RBLowerOpen(hi) -> walkExprUnsafeSites(uses, hi)
        case RBUpperOpen(lo) -> walkExprUnsafeSites(uses, lo)
      }
    }
    case ELiteral(_) -> {
    }
    case EPath(_) -> {
    }
    case ESelf -> {
    }
    case EResult -> {
    }
    case EError -> {
    }
  }
}

func walkEobUnsafeSites(uses: in List[Span], eob: in ExprOrBlock): Unit {
  match eob {
    case EOBExpr(e) -> walkExprUnsafeSites(uses, e)
    case EOBBlock(blk) -> walkBlockUnsafeSites(uses, blk)
  }
}

func walkBlockUnsafeSites(uses: in List[Span], blk: in Block): Unit {
  var i = 0
  while i < blk.statements.count {
    val st = blk.statements[i]
    match st.kind {
      case SExpr(x) -> walkExprUnsafeSites(uses, x)
      case SAssign(t, _, v) -> {
        walkExprUnsafeSites(uses, t)
        walkExprUnsafeSites(uses, v)
      }
      case SReturn(valOpt) -> {
        match valOpt {
          case Some(v) -> walkExprUnsafeSites(uses, v)
          case None -> {
          }
        }
      }
      case SThrow(x) -> walkExprUnsafeSites(uses, x)
      case SInvariant(x) -> walkExprUnsafeSites(uses, x)
      case SLocal(binding) -> {
        match binding {
          case LBVal(_, _, init) -> walkExprUnsafeSites(uses, init)
          case LBLet(_, _, init) -> walkExprUnsafeSites(uses, init)
          case LBVar(_, _, initOpt) -> {
            match initOpt {
              case Some(init) -> walkExprUnsafeSites(uses, init)
              case None -> {
              }
            }
          }
        }
      }
      case STry(body, catches, finally_) -> {
        walkBlockUnsafeSites(uses, body)
        var ci = 0
        while ci < catches.count {
          walkBlockUnsafeSites(uses, catches[ci].body)
          ci = ci + 1
        }
        match finally_ {
          case None -> {
          }
          case Some(fb) -> walkBlockUnsafeSites(uses, fb)
        }
      }
      case SDefer(body) -> walkBlockUnsafeSites(uses, body)
      case SScope(_, body) -> walkBlockUnsafeSites(uses, body)
      case SFor(_, _, iter, body) -> {
        walkExprUnsafeSites(uses, iter)
        walkBlockUnsafeSites(uses, body)
      }
      case SWhile(_, cond, body) -> {
        walkExprUnsafeSites(uses, cond)
        walkBlockUnsafeSites(uses, body)
      }
      case SLoop(_, body) -> walkBlockUnsafeSites(uses, body)
      case SRule(l, r) -> {
        walkExprUnsafeSites(uses, l)
        walkExprUnsafeSites(uses, r)
      }
      case SBreak(_) -> {
      }
      case SContinue(_) -> {
      }
      case SItem(_) -> {
      }
    }
    i = i + 1
  }
}

func checkUnsafeSites(fileLevel: in VerificationLevel, file: in SourceFile, blocks: in List[UnsafeUse]): Unit {
  if not vlIsProofRequired(fileLevel) {
    return
  }
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(fn) -> {
        val fnLevel = levelOfFunction(fileLevel, fn)
        if vlIsProofRequired(fnLevel) {
          val uses: List[Span] = newList()
          match fn.body {
            case None -> {
            }
            case Some(body) -> {
              match body {
                case FBExpr(e) -> walkExprUnsafeSites(uses, e)
                case FBBlock(blk) -> walkBlockUnsafeSites(uses, blk)
              }
            }
          }
          for sp in uses {
            blocks.add(UnsafeUse(function = fn.name, span = sp))
          }
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §8. V0001 — @proof_required package must not import @runtime_checked.
// ─────────────────────────────────────────────────────────────────────────────
func levelStringToMode(s: in String): VerificationLevel {
  if s == "proof_required" {
    return VLProofRequired
  }
  if s == "proof_required_unsafe" {
    return VLProofRequiredUnsafe
  }
  if s == "proof_required_checked" {
    return VLProofRequiredChecked
  }
  if s == "axiom" {
    return VLAxiom
  }
  VLRuntimeChecked
}

// The imports a file's checks read: each import of a package known by its interface as a view carrying
// what that import names (the package's own name, an `as` alias, the functions a selector imports), then
// every other entry as given.  A package known only by its level keeps the package-level check.
func importViews(file: in SourceFile, imports: in List[ImportedMeta]): List[ImportedMeta] {
  val views: List[ImportedMeta] = newList()
  for imp in file.imports {
    if imp.isExtern {
      continue
    }
    val pkgName = joinSegments(imp.path.segments)
    for meta in imports {
      if meta.name == pkgName and meta.perFunction {
        val sels: List[String] = newList()
        match imp.selector {
          case Some(ISSingle(item)) -> sels.add(selectedEntry(item))
          case Some(ISGroup(items)) -> {
            for item in items {
              sels.add(selectedEntry(item))
            }
          }
          case None -> ()
        }
        views.add(meta.copy(selected = sels))
        match imp.asAlias {
          case Some(alias) -> views.add(meta.copy(name = alias, selected = newList()))
          case None -> ()
        }
      }
    }
  }
  for meta in imports {
    if not meta.perFunction {
      views.add(meta)
    }
  }
  views
}

func selectedEntry(item: in ImportItem): String {
  val local = match item.asAlias { case Some(a) -> a; case None -> item.name }
  local + "\t" + item.name
}

func joinSegments(segs: in List[String]): String {
  var nm = ""
  var i = 0
  while i < segs.count {
    nm = if i == 0 { segs[i] } else { nm + "." + segs[i] }
    i = i + 1
  }
  nm
}

// A package known by its interface that lists functions but none a caller at `callerLevel` may call.  A
// package that lists no function (types only) offers nothing to reject.
func importOffersCallable(meta: in ImportedMeta, callerLevel: in VerificationLevel): Bool {
  if meta.functions.count == 0 {
    return true
  }
  for f in meta.functions {
    if f.pure or vlDominates(levelStringToMode(f.level), callerLevel) {
      return true
    }
  }
  false
}

func checkImportLevels(
  fileLevel: in VerificationLevel,
  file: in SourceFile,
  imports: in List[ImportedMeta],
  diag: in List[Diagnostic],
): Unit {
  if not vlIsProofRequired(fileLevel) {
    return
  }
  var i = 0
  while i < file.imports.count {
    val imp = file.imports[i]
    val segs = imp.path.segments
    val pkgName: String = if segs.count == 0 {
      ""
    } else {
      var nm = segs[0]
      var si = 1
      while si < segs.count {
        nm = nm + "." + segs[si]
        si = si + 1
      }
      nm
    }
    if pkgName != "" {
      var ji = 0
      while ji < imports.count {
        if imports[ji].name == pkgName and imports[ji].perFunction {
          // A package known by its interface is checked per function (V0002 at each call); V0001 is for an
          // import that gives a proof-required package nothing it may call.
          if not importOffersCallable(imports[ji], fileLevel) {
            diag.add(
              errorDiagnostic(
                "V0001",
                "proof-required package may not import '" + pkgName +
                  "': none of its public functions is @axiom, @pure or proof-required; mark callees @axiom or shift to @runtime_checked",
                imp.span
              )
            )
          }
        } else if imports[ji].name == pkgName {
          val calleeLevel = levelStringToMode(imports[ji].level)
          match calleeLevel {
            case VLRuntimeChecked -> {
              diag.add(
                errorDiagnostic(
                  "V0001",
                  "proof-required package may not import @runtime_checked package '" + pkgName +
                    "'; mark callees @axiom or shift to @runtime_checked",
                  imp.span
                )
              )
            }
            case _ -> {
            }
          }
        }
        ji = ji + 1
      }
    }
    i = i + 1
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §9. V0012 — await inside a try/catch/finally in an async func.
// The CLR verifier rejects AwaitUnsafeOnCompleted inside a protected region;
// diagnose at compile time instead of emitting invalid IL.
//
// Scope: all packages except @axiom kernel files.  @axiom files are excluded
// because they compile through the F# bootstrap emitter which can hoist awaits
// out of protected regions; the self-hosted emitter that compiles user code
// cannot.  The guard covers @runtime_checked, @proof_required,
// @proof_required_unsafe, @proof_required_checked, and unannotated packages.
// Stdlib.Http was restructured to hoist all awaits before try blocks (issue
// #2985).
// ─────────────────────────────────────────────────────────────────────────────
/// The calls that await in place (docs/01 §7.1) and which of them the target
/// cannot lower inside a protected region.
pub record ImplicitAwaits {
  /// `SymbolTable.asyncCallSites`: the calls bound to an `async func`.
  sites: Map[String, Bool]
  /// F0045: the operand of `?` awaits in place.
  propagateHazard: Bool
  /// F0046: any other direct call awaits in place.
  callHazard: Bool
}

pub func noImplicitAwaits(): ImplicitAwaits {
  val sites: Map[String, Bool] = newMap()
  ImplicitAwaits(sites = sites, propagateHazard = false, callHazard = false)
}

record AwaitTryCtx {
  fnName: String
  inTry: Bool
  implicit: ImplicitAwaits
  diag: List[Diagnostic]
}

func isImplicitAwait(ctx: in AwaitTryCtx, e: in Expr): Bool = ctx.implicit.sites.containsKey(recordCopySiteKey(e.span))

// The operand of `await`, `spawn` or `?`: a direct call there is consumed by
// it, so it is not itself reported as awaiting in place.
func walkConsumedCall(ctx: in AwaitTryCtx, e: in Expr): Unit {
  match e.kind {
    case EParen(inner) -> walkConsumedCall(ctx, inner)
    case ECall(fn, args) -> walkCallParts(ctx, fn, args)
    case _ -> walkExprForAwaitInTry(ctx, e)
  }
}

func walkCallParts(ctx: in AwaitTryCtx, fn: in Expr, args: in List[CallArg]): Unit {
  walkExprForAwaitInTry(ctx, fn)
  for a in args {
    match a {
      case CANamed(_, v, _) -> walkExprForAwaitInTry(ctx, v)
      case CAPositional(x) -> walkExprForAwaitInTry(ctx, x)
    }
  }
}

// Whether a value `e` yields comes from a call that awaits in place, through
// the parentheses, branches and blocks around it.
func yieldsImplicitAwait(ctx: in AwaitTryCtx, e: in Expr): Bool {
  match e.kind {
    case EParen(inner) -> yieldsImplicitAwait(ctx, inner)
    case ETry(inner) -> yieldsImplicitAwait(ctx, inner)
    case ECall(_, _) -> isImplicitAwait(ctx, e)
    case EIf(_, t, eo, _) -> branchYieldsImplicitAwait(ctx, t) or
      (match eo { case Some(eb) -> branchYieldsImplicitAwait(ctx, eb); case None -> false })
    case EMatch(_, arms) -> {
      var found = false
      for arm in arms {
        found = found or branchYieldsImplicitAwait(ctx, arm.body)
      }
      found
    }
    case EBlock(blk) -> branchYieldsImplicitAwait(ctx, EOBBlock(block = blk))
    case EUnsafe(blk) -> branchYieldsImplicitAwait(ctx, EOBBlock(block = blk))
    case _ -> false
  }
}

func branchYieldsImplicitAwait(ctx: in AwaitTryCtx, b: in ExprOrBlock): Bool {
  match b {
    case EOBExpr(e) -> yieldsImplicitAwait(ctx, e)
    case EOBBlock(blk) -> if blk.statements.count == 0 {
      false
    } else {
      match blk.statements[blk.statements.count - 1].kind {
        case SExpr(e) -> yieldsImplicitAwait(ctx, e)
        case _ -> false
      }
    }
  }
}

func walkExprOrBlockForAwaitInTry(ctx: in AwaitTryCtx, eob: in ExprOrBlock): Unit {
  match eob {
    case EOBExpr(e) -> walkExprForAwaitInTry(ctx, e)
    case EOBBlock(blk) -> walkBlockForAwaitInTry(ctx, blk)
  }
}

func walkExprForAwaitInTry(ctx: in AwaitTryCtx, e: in Expr): Unit {
  match e.kind {
    case EAwait(inner) -> {
      if ctx.inTry {
        ctx.diag.add(
          errorDiagnostic(
            "V0012",
            "await inside a try/catch/finally in async function '" + ctx.fnName +
              "' emits invalid IL; restructure to await before or after the try block",
            e.span
          )
        )
      }
      walkConsumedCall(ctx, inner)
    }
    case EParen(inner) -> walkExprForAwaitInTry(ctx, inner)
    case ETuple(exprs) -> {
      var i = 0
      while i < exprs.count {
        walkExprForAwaitInTry(ctx, exprs[i])
        i = i + 1
      }
    }
    case EList(exprs) -> {
      var i = 0
      while i < exprs.count {
        walkExprForAwaitInTry(ctx, exprs[i])
        i = i + 1
      }
    }
    case EIf(cond, thenB, elseOpt, _) -> {
      walkExprForAwaitInTry(ctx, cond)
      walkExprOrBlockForAwaitInTry(ctx, thenB)
      match elseOpt {
        case Some(elseB) -> walkExprOrBlockForAwaitInTry(ctx, elseB)
        case None -> {
        }
      }
    }
    case EMatch(scrutinee, arms) -> {
      walkExprForAwaitInTry(ctx, scrutinee)
      var i = 0
      while i < arms.count {
        match arms[i].guard {
          case Some(g) -> walkExprForAwaitInTry(ctx, g)
          case None -> {
          }
        }
        walkExprOrBlockForAwaitInTry(ctx, arms[i].body)
        i = i + 1
      }
    }
    case EYield(inner) -> walkExprForAwaitInTry(ctx, inner)
    case ESpawn(inner) -> walkConsumedCall(ctx, inner)
    case ETry(inner) -> walkExprForAwaitInTry(ctx, inner)
    case EOld(inner) -> walkExprForAwaitInTry(ctx, inner)
    case EPropagate(inner) -> {
      if ctx.inTry and ctx.implicit.propagateHazard and yieldsImplicitAwait(ctx, inner) {
        ctx.diag.add(
          errorDiagnostic(
            "F0045",
            "the `?` operator awaits a call to an async function in place inside a try/catch/finally in async " + "function '" +
              ctx.fnName +
              "', which this target cannot lower (a suspend point inside a protected region); await the call " +
              "explicitly before or after the try block",
            e.span
          )
        )
      }
      walkConsumedCall(ctx, inner)
    }
    case EPrefix(_, operand) -> walkExprForAwaitInTry(ctx, operand)
    case EBinop(_, lhs, rhs) -> {
      walkExprForAwaitInTry(ctx, lhs)
      walkExprForAwaitInTry(ctx, rhs)
    }
    case EAssign(target, _, value) -> {
      walkExprForAwaitInTry(ctx, target)
      walkExprForAwaitInTry(ctx, value)
    }
    case ECall(fn, args) -> {
      if ctx.inTry and ctx.implicit.callHazard and isImplicitAwait(ctx, e) {
        ctx.diag.add(
          errorDiagnostic(
            "F0046",
            "this call to an async function awaits in place inside a try/catch/finally in async function '" + ctx.fnName +
              "', which this target cannot lower (a suspend point inside a protected region); await the call " +
              "explicitly before or after the try block and use the result inside it",
            e.span
          )
        )
      }
      walkCallParts(ctx, fn, args)
    }
    case ETypeApp(fn, _) -> walkExprForAwaitInTry(ctx, fn)
    case EIndex(recv, indices) -> {
      walkExprForAwaitInTry(ctx, recv)
      var i = 0
      while i < indices.count {
        walkExprForAwaitInTry(ctx, indices[i])
        i = i + 1
      }
    }
    case EMember(recv, _) -> walkExprForAwaitInTry(ctx, recv)
    case EBlock(blk) -> walkBlockForAwaitInTry(ctx, blk)
    case EUnsafe(blk) -> walkBlockForAwaitInTry(ctx, blk)
    case ELambda(_, body) -> {
      val lambdaCtx = AwaitTryCtx(fnName = ctx.fnName, inTry = false, implicit = ctx.implicit, diag = ctx.diag)
      walkBlockForAwaitInTry(lambdaCtx, body)
    }
    case EInterpolated(segs) -> {
      var i = 0
      while i < segs.count {
        match segs[i] {
          case ISExpr(x) -> walkExprForAwaitInTry(ctx, x)
          case ISText(_, _) -> {
          }
        }
        i = i + 1
      }
    }
    case ERange(bound) -> {
      match bound {
        case RBClosed(lo, hi) -> {
          walkExprForAwaitInTry(ctx, lo)
          walkExprForAwaitInTry(ctx, hi)
        }
        case RBHalfOpen(lo, hi, _) -> {
          walkExprForAwaitInTry(ctx, lo)
          walkExprForAwaitInTry(ctx, hi)
        }
        case RBLowerOpen(hi) -> walkExprForAwaitInTry(ctx, hi)
        case RBUpperOpen(lo) -> walkExprForAwaitInTry(ctx, lo)
      }
    }
    case EForall(_, whereOpt, body, _) -> {
      match whereOpt {
        case Some(w) -> walkExprForAwaitInTry(ctx, w)
        case None -> {
        }
      }
      walkExprForAwaitInTry(ctx, body)
    }
    case EExists(_, whereOpt, body, _) -> {
      match whereOpt {
        case Some(w) -> walkExprForAwaitInTry(ctx, w)
        case None -> {
        }
      }
      walkExprForAwaitInTry(ctx, body)
    }
    case ELiteral(_) -> {
    }
    case EPath(_) -> {
    }
    case ESelf -> {
    }
    case EResult -> {
    }
    case EError -> {
    }
  }
}

func walkStmtForAwaitInTry(ctx: in AwaitTryCtx, st: in Statement): Unit {
  match st.kind {
    case SExpr(x) -> walkExprForAwaitInTry(ctx, x)
    case SLocal(binding) -> {
      match binding {
        case LBVal(_, _, init) -> walkExprForAwaitInTry(ctx, init)
        case LBLet(_, _, init) -> walkExprForAwaitInTry(ctx, init)
        case LBVar(_, _, initOpt) -> {
          match initOpt {
            case Some(init) -> walkExprForAwaitInTry(ctx, init)
            case None -> {
            }
          }
        }
      }
    }
    case SAssign(t, _, v) -> {
      walkExprForAwaitInTry(ctx, t)
      walkExprForAwaitInTry(ctx, v)
    }
    case SReturn(valOpt) -> {
      match valOpt {
        case Some(v) -> walkExprForAwaitInTry(ctx, v)
        case None -> {
        }
      }
    }
    case SThrow(x) -> walkExprForAwaitInTry(ctx, x)
    case STry(body, catches, finally_) -> {
      val innerCtx = AwaitTryCtx(fnName = ctx.fnName, inTry = true, implicit = ctx.implicit, diag = ctx.diag)
      walkBlockForAwaitInTry(innerCtx, body)
      var ci = 0
      while ci < catches.count {
        walkBlockForAwaitInTry(innerCtx, catches[ci].body)
        ci = ci + 1
      }
      match finally_ {
        case Some(fb) -> walkBlockForAwaitInTry(innerCtx, fb)
        case None -> {
        }
      }
    }
    case SDefer(body) -> walkBlockForAwaitInTry(ctx, body)
    case SScope(_, body) -> walkBlockForAwaitInTry(ctx, body)
    case SFor(_, _, iter, body) -> {
      walkExprForAwaitInTry(ctx, iter)
      walkBlockForAwaitInTry(ctx, body)
    }
    case SWhile(_, cond, body) -> {
      walkExprForAwaitInTry(ctx, cond)
      walkBlockForAwaitInTry(ctx, body)
    }
    case SLoop(_, body) -> walkBlockForAwaitInTry(ctx, body)
    case SInvariant(x) -> walkExprForAwaitInTry(ctx, x)
    case SRule(l, r) -> {
      walkExprForAwaitInTry(ctx, l)
      walkExprForAwaitInTry(ctx, r)
    }
    case SBreak(_) -> {
    }
    case SContinue(_) -> {
    }
    case SItem(_) -> {
    }
  }
}

func walkBlockForAwaitInTry(ctx: in AwaitTryCtx, blk: in Block): Unit {
  var i = 0
  while i < blk.statements.count {
    walkStmtForAwaitInTry(ctx, blk.statements[i])
    i = i + 1
  }
}

func checkFuncForAwaitInTry(fn: in FunctionDecl, implicit: in ImplicitAwaits, diag: in List[Diagnostic]): Unit {
  if fn.isAsync {
    match fn.body {
      case None -> {
      }
      case Some(body) -> {
        val ctx = AwaitTryCtx(fnName = fn.name, inTry = false, implicit = implicit, diag = diag)
        match body {
          case FBExpr(e) -> walkExprForAwaitInTry(ctx, e)
          case FBBlock(blk) -> walkBlockForAwaitInTry(ctx, blk)
        }
      }
    }
  }
}

func checkAwaitInTry(
  file: in SourceFile,
  fileLevel: in VerificationLevel,
  implicit: in ImplicitAwaits,
  diag: in List[Diagnostic],
): Unit {
  if vlIsAxiom(fileLevel) {
    return
  }
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(fn) -> checkFuncForAwaitInTry(fn, implicit, diag)
      case IRecord(decl) | IExposedRec(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case RMFunc(fn) -> checkFuncForAwaitInTry(fn, implicit, diag)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case IInterface(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMFunc(fn) -> checkFuncForAwaitInTry(fn, implicit, diag)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case IImpl(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMplFunc(fn) -> checkFuncForAwaitInTry(fn, implicit, diag)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case IProtected(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case PMFunc(fn) -> checkFuncForAwaitInTry(fn, implicit, diag)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §10. N0100 — native FFI boundary (docs/native-plan/05-ffi-design.md).
// ─────────────────────────────────────────────────────────────────────────────
// `NativePtr[T]` and the `nativeAddrOf` builtin are the raw side of the
// native target's FFI.  Outside `_kernel_native/` package files (which
// never pass through checkFile — the native bridge mode-checks only the
// user file) they are admitted only inside functions annotated
// `@unsafe_ffi`:
//
//   * a `NativePtr` type expression in a function signature or local
//     binding requires the enclosing function to carry `@unsafe_ffi`;
//   * a `nativeAddrOf(x)` call requires `@unsafe_ffi`, and its operand
//     must be a bare identifier bound by a `var` local of the same
//     function (a stack slot whose address is meaningful);
//   * the produced pointer must not escape the function frame: returning
//     a `nativeAddrOf(...)` expression (explicitly, from an
//     expression-bodied function, or as a block's trailing value) is
//     rejected, and record / exposed record / union fields typed
//     `NativePtr` are rejected unconditionally (heap storage outlives
//     any frame);
//   * `extern func` parameter / return positions are exempt — the
//     declaration itself is the audited boundary.
//
// Runs at every verification level.  Deeper escape analysis (aliasing
// through an intermediate local, container elements) is out of scope
// here; those pointers are still confined to `@unsafe_ffi` code by the
// placement rule.
record N0100Ctx {
  diag: List[Diagnostic]
  fnName: String
  unsafeFfi: Bool
  boundaryFile: Bool
  varNames: Map[String, Bool]
}

func typeMentionsNativePtr(t: in TypeExpr): Bool {
  match t.kind {
    case TRef(path) -> path.segments.count > 0 and
      (
        path.segments[path.segments.count - 1] == "NativePtr" or
          path.segments[path.segments.count - 1] == "NativeUserdata"
      )
    case TGenericApp(head, args) -> {
      if head.segments.count > 0 and head.segments[head.segments.count - 1] == "NativePtr" {
        return true
      }
      var i = 0
      while i < args.count {
        match args[i] {
          case TAType(inner) -> {
            if typeMentionsNativePtr(inner) {
              return true
            }
          }
          case TAValue(_) -> {
          }
        }
        i = i + 1
      }
      false
    }
    case TArray(_, element) -> typeMentionsNativePtr(element)
    case TSlice(element) -> typeMentionsNativePtr(element)
    case TTuple(types) -> {
      var i = 0
      while i < types.count {
        if typeMentionsNativePtr(types[i]) {
          return true
        }
        i = i + 1
      }
      false
    }
    case TNullable(inner) -> typeMentionsNativePtr(inner)
    case TFunction(parameters, retTy) -> {
      var i = 0
      while i < parameters.count {
        if typeMentionsNativePtr(parameters[i]) {
          return true
        }
        i = i + 1
      }
      typeMentionsNativePtr(retTy)
    }
    case TParen(inner) -> typeMentionsNativePtr(inner)
    case _ -> false
  }
}

func isNativeAddrOfCall(e: in Expr): Bool {
  match e.kind {
    case ECall(fn, _) -> {
      match fn.kind {
        case EPath(path) -> path.segments.count == 1 and path.segments[0] == "nativeAddrOf"
        case _ -> false
      }
    }
    case EParen(inner) -> isNativeAddrOfCall(inner)
    case _ -> false
  }
}

// `externAsObject(x)` upcasts an extern value to the host's root object type
// and is placement-gated to the extern boundary (N0103, D212).
func isExternUpcastCall(e: in Expr): Bool {
  match e.kind {
    case ECall(fn, _) -> {
      match fn.kind {
        case EPath(path) -> path.segments.count == 1 and path.segments[0] == "externAsObject"
        case _ -> false
      }
    }
    case EParen(inner) -> isExternUpcastCall(inner)
    case _ -> false
  }
}

// `nativeNullPtr()` produces a NativePtr[Byte] and is placement-gated
// like nativeAddrOf (no operand or escape rules — a null pointer
// references no frame).
func isNativeNullPtrCall(e: in Expr): Bool {
  match e.kind {
    case ECall(fn, _) -> {
      match fn.kind {
        case EPath(path) -> path.segments.count == 1 and path.segments[0] == "nativeNullPtr"
        case _ -> false
      }
    }
    case EParen(inner) -> isNativeNullPtrCall(inner)
    case _ -> false
  }
}

// `nativeLoadByte(p, offset)` / `nativeStoreByte(p, offset, value)` read
// and write C memory, and `nativeKeepCallback(f)` / `nativeReleaseCallback(p)`
// pin and unpin a closure as a C pointer (D229), so they are placement-gated
// like `nativeNullPtr`;
// their arguments are walked as ordinary expressions (D161).
func isNativeByteAccessCall(e: in Expr): Bool {
  match e.kind {
    case ECall(fn, _) -> {
      match fn.kind {
        case EPath(path) -> path.segments.count == 1 and
          (
            path.segments[0] == "nativeLoadByte" or path.segments[0] == "nativeStoreByte" or
              path.segments[0] == "nativeKeepCallback" or
              path.segments[0] == "nativeReleaseCallback"
          )
        case _ -> false
      }
    }
    case EParen(inner) -> isNativeByteAccessCall(inner)
    case _ -> false
  }
}

func n0100Placement(ctx: in N0100Ctx, sp: in Span): Unit {
  ctx.diag.add(
    errorDiagnostic(
      "N0100",
      "NativePtr[T], nativeAddrOf, nativeNullPtr, nativeLoadByte/nativeStoreByte and nativeKeepCallback/nativeReleaseCallback are only allowed in @unsafe_ffi functions and _kernel_native/ packages (function '" +
        ctx.fnName +
        "')",
      sp
    )
  )
}

// Collect every `var` local name declared anywhere in the function body
// (including nested blocks and lambda bodies) as candidate nativeAddrOf
// operands.
func n0100CollectVars(ctx: in N0100Ctx, b: in Block): Unit {
  var i = 0
  while i < b.statements.count {
    match b.statements[i].kind {
      case SLocal(binding) -> {
        match binding {
          case LBVar(name, _, _) -> {
            if not ctx.varNames.containsKey(name) {
              ctx.varNames.add(name, true)
            }
          }
          case _ -> {
          }
        }
      }
      case _ -> {
      }
    }
    n0100CollectVarsStmt(ctx, b.statements[i].kind)
    i = i + 1
  }
}

func n0100CollectVarsStmt(ctx: in N0100Ctx, sk: in StatementKind): Unit {
  match sk {
    case STry(body, catches, finally_) -> {
      n0100CollectVars(ctx, body)
      var ci = 0
      while ci < catches.count {
        n0100CollectVars(ctx, catches[ci].body)
        ci = ci + 1
      }
      match finally_ {
        case Some(fb) -> n0100CollectVars(ctx, fb)
        case None -> {
        }
      }
    }
    case SDefer(body) -> n0100CollectVars(ctx, body)
    case SScope(_, body) -> n0100CollectVars(ctx, body)
    case SFor(_, _, _, body) -> n0100CollectVars(ctx, body)
    case SWhile(_, _, body) -> n0100CollectVars(ctx, body)
    case SLoop(_, body) -> n0100CollectVars(ctx, body)
    case SLocal(binding) -> {
      match binding {
        case LBVal(_, _, init) -> n0100CollectVarsExpr(ctx, init)
        case LBVar(_, _, init) -> {
          match init {
            case Some(e) -> n0100CollectVarsExpr(ctx, e)
            case None -> {
            }
          }
        }
        case LBLet(_, _, init) -> n0100CollectVarsExpr(ctx, init)
      }
    }
    case SExpr(expr) -> n0100CollectVarsExpr(ctx, expr)
    case SReturn(value) -> {
      match value {
        case Some(e) -> n0100CollectVarsExpr(ctx, e)
        case None -> {
        }
      }
    }
    case SAssign(_, _, value) -> n0100CollectVarsExpr(ctx, value)
    case _ -> {
    }
  }
}

func n0100CollectVarsExpr(ctx: in N0100Ctx, e: in Expr): Unit {
  match e.kind {
    // ELambda deliberately NOT descended: a lambda body is its own
    // frame, so its `var` locals must not admit nativeAddrOf in the
    // enclosing function (nor vice versa) — n0100Expr walks lambda
    // bodies with a freshly scoped ctx instead (#4734).
    case EBlock(block) -> n0100CollectVars(ctx, block)
    case EUnsafe(block) -> n0100CollectVars(ctx, block)
    case EIf(cond, thenBranch, elseBranch, _) -> {
      n0100CollectVarsExpr(ctx, cond)
      n0100CollectVarsEob(ctx, thenBranch)
      match elseBranch {
        case Some(eb) -> n0100CollectVarsEob(ctx, eb)
        case None -> {
        }
      }
    }
    case EMatch(scrutinee, arms) -> {
      n0100CollectVarsExpr(ctx, scrutinee)
      var ai = 0
      while ai < arms.count {
        n0100CollectVarsEob(ctx, arms[ai].body)
        ai = ai + 1
      }
    }
    case ECall(fn, args) -> {
      n0100CollectVarsExpr(ctx, fn)
      var i = 0
      while i < args.count {
        match args[i] {
          case CANamed(_, value, _) -> n0100CollectVarsExpr(ctx, value)
          case CAPositional(inner) -> n0100CollectVarsExpr(ctx, inner)
        }
        i = i + 1
      }
    }
    case EParen(inner) -> n0100CollectVarsExpr(ctx, inner)
    case EBinop(_, lhs, rhs) -> {
      n0100CollectVarsExpr(ctx, lhs)
      n0100CollectVarsExpr(ctx, rhs)
    }
    case EPrefix(_, operand) -> n0100CollectVarsExpr(ctx, operand)
    case _ -> {
    }
  }
}

func n0100CollectVarsEob(ctx: in N0100Ctx, eob: in ExprOrBlock): Unit {
  match eob {
    case EOBExpr(expr) -> n0100CollectVarsExpr(ctx, expr)
    case EOBBlock(block) -> n0100CollectVars(ctx, block)
  }
}

// Walk expressions for nativeAddrOf uses (placement + operand rules).
func n0100Expr(ctx: in N0100Ctx, e: in Expr): Unit {
  n0100BufferPointerEscape(ctx, e)
  if isExternUpcastCall(e) and not (ctx.unsafeFfi or ctx.boundaryFile) {
    ctx.diag.add(
      errorDiagnostic(
        "N0103",
        "externAsObject is only allowed in a file or a function annotated @unsafe_ffi (function '" + ctx.fnName +
          "'): an extern type has no subtype relation to the host's root object in safe code",
        e.span
      )
    )
  }
  if isNativeNullPtrCall(e) {
    if not ctx.unsafeFfi {
      n0100Placement(ctx, e.span)
    }
    return
  }
  if isNativeByteAccessCall(e) and not ctx.unsafeFfi {
    n0100Placement(ctx, e.span)
  }
  if isNativeAddrOfCall(e) {
    if not ctx.unsafeFfi {
      n0100Placement(ctx, e.span)
      return
    }
    match e.kind {
      case ECall(_, args) -> {
        var ok = false
        if args.count == 1 {
          match args[0] {
            case CAPositional(operand) -> {
              match operand.kind {
                case EPath(path) -> {
                  if path.segments.count == 1 and ctx.varNames.containsKey(path.segments[0]) {
                    ok = true
                  }
                }
                case _ -> {
                }
              }
            }
            case CANamed(_, _, _) -> {
            }
          }
        }
        if not ok {
          ctx.diag.add(
            errorDiagnostic(
              "N0100",
              "the operand of nativeAddrOf must be a mutable (var) local of the enclosing function ('" + ctx.fnName + "')",
              e.span
            )
          )
        }
      }
      case _ -> {
      }
    }
    return
  }
  match e.kind {
    case ECall(fn, args) -> {
      n0100Expr(ctx, fn)
      var i = 0
      while i < args.count {
        match args[i] {
          case CANamed(_, value, _) -> n0100Expr(ctx, value)
          case CAPositional(inner) -> n0100Expr(ctx, inner)
        }
        i = i + 1
      }
    }
    case EParen(inner) -> n0100Expr(ctx, inner)
    case ETuple(exprs) -> n0100ExprList(ctx, exprs)
    case EList(exprs) -> n0100ExprList(ctx, exprs)
    case EIf(cond, thenBranch, elseBranch, _) -> {
      n0100Expr(ctx, cond)
      n0100Eob(ctx, thenBranch)
      match elseBranch {
        case Some(eb) -> n0100Eob(ctx, eb)
        case None -> {
        }
      }
    }
    case EMatch(scrutinee, arms) -> {
      n0100Expr(ctx, scrutinee)
      var ai = 0
      while ai < arms.count {
        match arms[ai].guard {
          case Some(g) -> n0100Expr(ctx, g)
          case None -> {
          }
        }
        n0100Eob(ctx, arms[ai].body)
        ai = ai + 1
      }
    }
    case ELambda(lparams, body) -> {
      // A lambda parameter written `NativePtr[T]` is the raw side of the FFI
      // like any other `NativePtr` type expression.
      if not ctx.unsafeFfi {
        for lp in lparams {
          match lp.ty {
            case Some(te) -> if typeMentionsNativePtr(te) { n0100Placement(ctx, lp.span) }
            case None -> ()
          }
        }
      }
      n0100LambdaBody(ctx, body)
    }
    case EBlock(block) -> n0100Block(ctx, block)
    case EUnsafe(block) -> n0100Block(ctx, block)
    case EAwait(inner) -> n0100Expr(ctx, inner)
    case EYield(inner) -> n0100Expr(ctx, inner)
    case ESpawn(inner) -> n0100Expr(ctx, inner)
    case ETry(inner) -> n0100Expr(ctx, inner)
    case EPropagate(inner) -> n0100Expr(ctx, inner)
    case EPrefix(_, operand) -> n0100Expr(ctx, operand)
    case EBinop(_, lhs, rhs) -> {
      n0100Expr(ctx, lhs)
      n0100Expr(ctx, rhs)
    }
    case EIndex(receiver, indices) -> {
      n0100Expr(ctx, receiver)
      n0100ExprList(ctx, indices)
    }
    case EMember(receiver, _) -> n0100Expr(ctx, receiver)
    case EAssign(target, _, value) -> {
      n0100Expr(ctx, target)
      n0100Expr(ctx, value)
    }
    case _ -> {
    }
  }
}

// `b.withPointer({ p: NativePtr[T] -> ... })` and `b.withMutPointer(...)` lend a
// buffer's storage for the duration of the closure (D187), so the pointer `p`
// may not outlive it: it may appear only as an argument of a call or as the
// receiver of a member access.  Returning it, binding it, assigning it or
// capturing it in an inner closure is `N0102`.  Deeper aliasing is out of scope,
// as for `nativeAddrOf`; the placement rule still confines the pointer to
// `@unsafe_ffi` code.
func n0100BufferPointerEscape(ctx: in N0100Ctx, e: in Expr): Unit {
  match e.kind {
    case ECall(fn, args) -> match fn.kind {
      case EMember(_, member) -> {
        if (member == "withPointer" or member == "withMutPointer") and args.count == 1 {
          val arg = match args[0] { case CAPositional(x) -> x; case CANamed(_, x, _) -> x }
          match arg.kind {
            case ELambda(lparams, body) -> if lparams.count == 1 { n0100PointerUses(ctx, lparams[0].name, body, e.span) }
            case _ -> ()
          }
        }
      }
      case _ -> ()
    }
    case _ -> ()
  }
}

func isPathNamed(e: in Expr, name: in String): Bool {
  match e.kind {
    case EPath(p) -> p.segments.count == 1 and p.segments[0] == name
    case _ -> false
  }
}

func n0100PointerUses(ctx: in N0100Ctx, name: in String, body: in Block, sp: in Span): Unit {
  val total: List[Int] = newList()
  val allowed: List[Int] = newList()
  val captured: List[Int] = newList()
  val probe = { x: Expr ->
    if isPathNamed(x, name) {
      total.add(1)
    }
    match x.kind {
      case ECall(_, cargs) -> {
        for ca in cargs {
          val ae = match ca { case CAPositional(a) -> a; case CANamed(_, a, _) -> a }
          if isPathNamed(ae, name) {
            allowed.add(1)
          }
        }
      }
      case EMember(recv, _) -> if isPathNamed(recv, name) { allowed.add(1) }
      // An inner closure that mentions the pointer holds it past the call,
      // wherever in that closure it appears.
      case ELambda(_, inner) -> if n0100BlockMentions(inner, name) { captured.add(1) }
      case _ -> ()
    }
    x
  }
  val _ = mapBlock(body, probe)
  if total.count > allowed.count or captured.count > 0 {
    ctx.diag.add(
      errorDiagnostic(
        "N0102",
        "the pointer '" + name +
          "' is lent to the closure and may not escape it: use it only as a call argument or a member receiver, not as a value to return, bind, assign or capture",
        sp
      )
    )
  }
}

func n0100BlockMentions(b: in Block, name: in String): Bool {
  val seen: List[Int] = newList()
  val probe = { x: Expr -> if isPathNamed(x, name) { seen.add(1) }; x }
  val _ = mapBlock(b, probe)
  seen.count > 0
}

// A lambda body is its own stack frame: nativeAddrOf inside it may
// target only the lambda's own `var` locals — an enclosing function's
// `var` reaches the lambda as a by-value capture (a heap field of the
// closure), whose address is not a stack slot (#4734).
func n0100LambdaBody(outer: in N0100Ctx, body: in Block): Unit {
  val inner = N0100Ctx(
    diag = outer.diag,
    fnName = outer.fnName,
    unsafeFfi = outer.unsafeFfi,
    boundaryFile = outer.boundaryFile,
    varNames = newMap()
  )
  n0100CollectVars(inner, body)
  n0100Block(inner, body)
}

func n0100ExprList(ctx: in N0100Ctx, exprs: in List[Expr]): Unit {
  var i = 0
  while i < exprs.count {
    n0100Expr(ctx, exprs[i])
    i = i + 1
  }
}

func n0100Eob(ctx: in N0100Ctx, eob: in ExprOrBlock): Unit {
  match eob {
    case EOBExpr(expr) -> n0100Expr(ctx, expr)
    case EOBBlock(block) -> n0100Block(ctx, block)
  }
}

func n0100Block(ctx: in N0100Ctx, b: in Block): Unit {
  var i = 0
  while i < b.statements.count {
    n0100Stmt(ctx, b.statements[i].kind, b.statements[i].span)
    i = i + 1
  }
}

func n0100Stmt(ctx: in N0100Ctx, sk: in StatementKind, sp: in Span): Unit {
  match sk {
    case SLocal(binding) -> {
      match binding {
        case LBVal(_, tyOpt, init) -> {
          n0100LocalTy(ctx, tyOpt, sp)
          n0100Expr(ctx, init)
        }
        case LBVar(_, tyOpt, init) -> {
          n0100LocalTy(ctx, tyOpt, sp)
          match init {
            case Some(e) -> n0100Expr(ctx, e)
            case None -> {
            }
          }
        }
        case LBLet(_, tyOpt, init) -> {
          n0100LocalTy(ctx, tyOpt, sp)
          n0100Expr(ctx, init)
        }
      }
    }
    case SAssign(target, _, value) -> {
      n0100Expr(ctx, target)
      n0100Expr(ctx, value)
    }
    case SReturn(value) -> {
      match value {
        case Some(e) -> {
          if ctx.unsafeFfi and isNativeAddrOfCall(e) {
            ctx.diag.add(
              errorDiagnostic(
                "N0100",
                "the pointer produced by nativeAddrOf must not escape the function frame (returned from '" + ctx.fnName + "')",
                e.span
              )
            )
          }
          n0100Expr(ctx, e)
        }
        case None -> {
        }
      }
    }
    case SThrow(expr) -> n0100Expr(ctx, expr)
    case STry(body, catches, finally_) -> {
      n0100Block(ctx, body)
      var ci = 0
      while ci < catches.count {
        n0100Block(ctx, catches[ci].body)
        ci = ci + 1
      }
      match finally_ {
        case Some(fb) -> n0100Block(ctx, fb)
        case None -> {
        }
      }
    }
    case SDefer(body) -> n0100Block(ctx, body)
    case SScope(_, body) -> n0100Block(ctx, body)
    case SFor(_, _, iter, body) -> {
      n0100Expr(ctx, iter)
      n0100Block(ctx, body)
    }
    case SWhile(_, cond, body) -> {
      n0100Expr(ctx, cond)
      n0100Block(ctx, body)
    }
    case SLoop(_, body) -> n0100Block(ctx, body)
    case SInvariant(expr) -> n0100Expr(ctx, expr)
    case SExpr(expr) -> n0100Expr(ctx, expr)
    case _ -> {
    }
  }
}

func n0100LocalTy(ctx: in N0100Ctx, tyOpt: in Option[TypeExpr], sp: in Span): Unit {
  if ctx.unsafeFfi {
    return
  }
  match tyOpt {
    case Some(t) -> {
      if typeMentionsNativePtr(t) {
        n0100Placement(ctx, sp)
      }
    }
    case None -> {
    }
  }
}

func n0100CheckFn(diag: in List[Diagnostic], boundaryFile: in Bool, fn: in FunctionDecl): Unit {
  var unsafeFfi = false
  match findAnnotation("unsafe_ffi", fn.annotations) {
    case Some(_) -> {
      unsafeFfi = true
    }
    case None -> {
    }
  }
  val ctx = N0100Ctx(
    diag = diag,
    fnName = fn.name,
    unsafeFfi = unsafeFfi,
    boundaryFile = boundaryFile,
    varNames = newMap()
  )
  if not unsafeFfi {
    var pi = 0
    while pi < fn.params.count {
      if typeMentionsNativePtr(fn.params[pi].ty) {
        n0100Placement(ctx, fn.span)
      }
      pi = pi + 1
    }
    match fn.ret {
      case Some(rt) -> {
        if typeMentionsNativePtr(rt) {
          n0100Placement(ctx, fn.span)
        }
      }
      case None -> {
      }
    }
  }
  match fn.body {
    case Some(fb) -> {
      match fb {
        case FBBlock(block) -> {
          if unsafeFfi {
            n0100CollectVars(ctx, block)
            // A trailing nativeAddrOf expression is the function's value —
            // the same frame escape as an explicit return of it.
            if block.statements.count > 0 {
              match block.statements[block.statements.count - 1].kind {
                case SExpr(tail) -> {
                  if isNativeAddrOfCall(tail) {
                    ctx.diag.add(
                      errorDiagnostic(
                        "N0100",
                        "the pointer produced by nativeAddrOf must not escape the function frame (returned from '" + fn.name + "')",
                        tail.span
                      )
                    )
                  }
                }
                case _ -> {
                }
              }
            }
          }
          n0100Block(ctx, block)
        }
        case FBExpr(expr) -> {
          if unsafeFfi and isNativeAddrOfCall(expr) {
            ctx.diag.add(
              errorDiagnostic(
                "N0100",
                "the pointer produced by nativeAddrOf must not escape the function frame (returned from '" + fn.name + "')",
                expr.span
              )
            )
          }
          n0100Expr(ctx, expr)
        }
      }
    }
    case None -> {
    }
  }
}

func n0100CheckRecordFields(
  diag: in List[Diagnostic],
  boundaryFile: in Bool,
  typeName: in String,
  members: in List[RecordMember],
): Unit {
  var i = 0
  while i < members.count {
    match members[i] {
      case RMField(field) -> {
        if typeMentionsNativePtr(field.ty) {
          diag.add(
            errorDiagnostic(
              "N0100",
              "field '" + field.name + "' of '" + typeName +
                "' is typed NativePtr[T]; raw pointers must not be stored in heap types",
              field.span
            )
          )
        }
      }
      case RMFunc(fn) -> n0100CheckFn(diag, boundaryFile, fn)
      case RMInvariant(_) -> {
      }
    }
    i = i + 1
  }
}

pub func checkNativeFfiBoundary(file: in SourceFile, diag: in List[Diagnostic]): Unit {
  val boundaryFile = match findAnnotation("unsafe_ffi", file.fileAnnotations) {
    case Some(_) -> true
    case None -> false
  }
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(fn) -> n0100CheckFn(diag, boundaryFile, fn)
      case IImpl(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMplFunc(fn) -> n0100CheckFn(diag, boundaryFile, fn)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case IRecord(decl) -> {
        // A foreign record is part of the audited FFI boundary: it belongs in a
        // file that declares itself one with a file-level `@unsafe_ffi`
        // (stdlib `_kernel_native/` files are not mode-checked at all).
        if decl.isForeign {
          if not boundaryFile {
            diag.add(
              errorDiagnostic(
                "N0101",
                "'foreign record " + decl.name +
                  "' is allowed only in a file annotated @unsafe_ffi (or a _kernel_native/ stdlib package): a C-layout struct is part of the audited FFI boundary, and a library's safe surface takes ordinary Lyric records",
                decl.span
              )
            )
          }
        } else {
          n0100CheckRecordFields(diag, boundaryFile, decl.name, decl.members)
        }
      }
      case IExposedRec(decl) -> n0100CheckRecordFields(diag, boundaryFile, decl.name, decl.members)
      case IUnion(decl) -> {
        var ci = 0
        while ci < decl.cases.count {
          val c = decl.cases[ci]
          var fi = 0
          while fi < c.fields.count {
            var fieldTy = TypeExpr(kind = TUnit, span = c.span)
            match c.fields[fi] {
              case UFNamed(_, ty, _) -> {
                fieldTy = ty
              }
              case UFPos(ty, _) -> {
                fieldTy = ty
              }
            }
            if typeMentionsNativePtr(fieldTy) {
              diag.add(
                errorDiagnostic(
                  "N0100",
                  "case '" + c.name + "' of '" + decl.name +
                    "' carries a NativePtr[T] payload; raw pointers must not be stored in heap types",
                  c.span
                )
              )
            }
            fi = fi + 1
          }
          ci = ci + 1
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §10b. V0014 / V0034 — a spawned task must be joined by a scope (docs/68 §4).
//
// V0034: a `spawn` is allowed only lexically inside a `scope { }` of the same
// function or lambda body.  A discarded `spawn` statement outside a scope keeps
// its V0014 (below); every other `spawn` outside a scope is V0034.
//
// D119: `spawn e` produces a task that must be awaited or joined by an
// enclosing `scope { }`.  This pass rejects the unambiguous fire-and-forget
// case — a `spawn` used in *statement position* (its result discarded) that is
// not lexically inside a `scope`.  Inside a `scope`, a bare `spawn` statement is
// fine (the scope joins the task at exit); as an `await` operand or a binding
// initialiser it is consumed by construction.  Broader consumption analysis
// (a `val` bound to a spawn but never awaited; a spawn flowing into a value
// position) is a documented follow-up — the value-position case is already
// diagnosed by the native backend at codegen.  `scope`/lambda boundaries are
// tracked: a lambda body starts a fresh (out-of-scope) context because a lambda
// may outlive the enclosing scope.
// ─────────────────────────────────────────────────────────────────────────────
record SpawnCtx {
  fnName: String
  inScope: Bool
  diag: List[Diagnostic]
}

// True when `e` is a `spawn` expression (through redundant parentheses).
func isSpawnExprMc(e: in Expr): Bool {
  match e.kind {
    case ESpawn(_) -> true
    case EParen(inner) -> isSpawnExprMc(inner)
    case _ -> false
  }
}

// The operand of a `spawn` expression (through redundant parentheses), or None.
func spawnOperandMc(e: in Expr): Option[Expr] {
  match e.kind {
    case ESpawn(inner) -> Some(value = inner)
    case EParen(inner) -> spawnOperandMc(inner)
    case _ -> None
  }
}

// V0034: a `spawn` is only allowed lexically inside a `scope { }` of the same
// function or lambda body (docs/68 §4): the scope is what joins the task and
// carries its failure, and a lambda may outlive an enclosing scope, so a
// lambda body needs a scope of its own.
func reportSpawnOutsideScopeMc(ctx: in SpawnCtx, span: in Span): Unit {
  ctx.diag.add(
    errorDiagnostic(
      "V0034",
      "`spawn` outside a `scope { }` in '" + ctx.fnName + "': a spawned task must be joined by an enclosing scope, " +
        "which also cancels its siblings and propagates its failure. Wrap the `spawn` (and the `await`s that use " +
        "its handle) in a `scope { ... }` block; a lambda body needs its own scope.",
      span
    )
  )
}

// `valuePos` = is this expr-or-block's value used?  A block's value-position
// flows to its trailing statement (walkBlockForSpawn), which is what decides
// whether a *trailing* `spawn` is consumed (returned) or discarded.
func walkExprOrBlockForSpawn(ctx: in SpawnCtx, valuePos: in Bool, eob: in ExprOrBlock): Unit {
  match eob {
    case EOBExpr(e) -> walkExprForSpawn(ctx, valuePos, e)
    case EOBBlock(blk) -> walkBlockForSpawn(ctx, valuePos, blk)
  }
}

// Walk an expression looking for statement-bearing sub-nodes (blocks, lambdas)
// where a discarded `spawn` could appear.  A `spawn` in pure expression
// position is not flagged here (only statement position is); this walk descends
// to reach nested statements, resetting `inScope` at lambda boundaries and
// threading `valuePos` so a trailing spawn inside an `if`/`match` branch inherits
// whether the branch's value is used.  Operand sub-expressions are always in
// value position (their value is consumed by the operator/call), so they recurse
// with `valuePos = true`; only the value-transparent forms (EParen, EBlock,
// EUnsafe, ETry) and the branch bodies of EIf/EMatch propagate the incoming
// `valuePos`.
func walkExprForSpawn(ctx: in SpawnCtx, valuePos: in Bool, e: in Expr): Unit {
  match e.kind {
    case EAwait(inner) -> walkExprForSpawn(ctx, true, inner)
    case EParen(inner) -> walkExprForSpawn(ctx, valuePos, inner)
    case ETuple(exprs) -> {
      var i = 0
      while i < exprs.count {
        walkExprForSpawn(ctx, true, exprs[i])
        i = i + 1
      }
    }
    case EList(exprs) -> {
      var i = 0
      while i < exprs.count {
        walkExprForSpawn(ctx, true, exprs[i])
        i = i + 1
      }
    }
    case EIf(cond, thenB, elseOpt, _) -> {
      walkExprForSpawn(ctx, true, cond)
      walkExprOrBlockForSpawn(ctx, valuePos, thenB)
      match elseOpt {
        case Some(elseB) -> walkExprOrBlockForSpawn(ctx, valuePos, elseB)
        case None -> {
        }
      }
    }
    case EMatch(scrutinee, arms) -> {
      walkExprForSpawn(ctx, true, scrutinee)
      var i = 0
      while i < arms.count {
        match arms[i].guard {
          case Some(g) -> walkExprForSpawn(ctx, true, g)
          case None -> {
          }
        }
        walkExprOrBlockForSpawn(ctx, valuePos, arms[i].body)
        i = i + 1
      }
    }
    case EYield(inner) -> walkExprForSpawn(ctx, true, inner)
    case ESpawn(inner) -> {
      if not ctx.inScope {
        reportSpawnOutsideScopeMc(ctx, e.span)
      }
      walkExprForSpawn(ctx, true, inner)
    }
    case ETry(inner) -> walkExprForSpawn(ctx, valuePos, inner)
    case EOld(inner) -> walkExprForSpawn(ctx, true, inner)
    case EPropagate(inner) -> walkExprForSpawn(ctx, true, inner)
    case EPrefix(_, operand) -> walkExprForSpawn(ctx, true, operand)
    case EBinop(_, lhs, rhs) -> {
      walkExprForSpawn(ctx, true, lhs)
      walkExprForSpawn(ctx, true, rhs)
    }
    case EAssign(target, _, value) -> {
      walkExprForSpawn(ctx, true, target)
      walkExprForSpawn(ctx, true, value)
    }
    case ECall(fn, args) -> {
      walkExprForSpawn(ctx, true, fn)
      var i = 0
      while i < args.count {
        match args[i] {
          case CANamed(_, v, _) -> walkExprForSpawn(ctx, true, v)
          case CAPositional(x) -> walkExprForSpawn(ctx, true, x)
        }
        i = i + 1
      }
    }
    case ETypeApp(fn, _) -> walkExprForSpawn(ctx, true, fn)
    case EIndex(recv, indices) -> {
      walkExprForSpawn(ctx, true, recv)
      var i = 0
      while i < indices.count {
        walkExprForSpawn(ctx, true, indices[i])
        i = i + 1
      }
    }
    case EMember(recv, _) -> walkExprForSpawn(ctx, true, recv)
    case EBlock(blk) -> walkBlockForSpawn(ctx, valuePos, blk)
    case EUnsafe(blk) -> walkBlockForSpawn(ctx, valuePos, blk)
    case ELambda(_, body) -> {
      // A lambda body is its own value-position context (it returns its value);
      // reset inScope because the lambda may outlive the enclosing scope.
      val lambdaCtx = SpawnCtx(fnName = ctx.fnName, inScope = false, diag = ctx.diag)
      walkBlockForSpawn(lambdaCtx, true, body)
    }
    case EInterpolated(segs) -> {
      var i = 0
      while i < segs.count {
        match segs[i] {
          case ISExpr(x) -> walkExprForSpawn(ctx, true, x)
          case ISText(_, _) -> {
          }
        }
        i = i + 1
      }
    }
    case ERange(bound) -> {
      match bound {
        case RBClosed(lo, hi) -> {
          walkExprForSpawn(ctx, true, lo)
          walkExprForSpawn(ctx, true, hi)
        }
        case RBHalfOpen(lo, hi, _) -> {
          walkExprForSpawn(ctx, true, lo)
          walkExprForSpawn(ctx, true, hi)
        }
        case RBLowerOpen(hi) -> walkExprForSpawn(ctx, true, hi)
        case RBUpperOpen(lo) -> walkExprForSpawn(ctx, true, lo)
      }
    }
    case EForall(_, whereOpt, body, _) -> {
      match whereOpt {
        case Some(w) -> walkExprForSpawn(ctx, true, w)
        case None -> {
        }
      }
      walkExprForSpawn(ctx, true, body)
    }
    case EExists(_, whereOpt, body, _) -> {
      match whereOpt {
        case Some(w) -> walkExprForSpawn(ctx, true, w)
        case None -> {
        }
      }
      walkExprForSpawn(ctx, true, body)
    }
    case ELiteral(_) -> {
    }
    case EPath(_) -> {
    }
    case ESelf -> {
    }
    case EResult -> {
    }
    case EError -> {
    }
  }
}

// `stmtValuePos` = is *this statement's* value used?  It is true only for the
// trailing statement of a block that is itself in value position (a function or
// lambda body, an expression-block, or a value-context `if`/`match` branch).  A
// `spawn` in statement position is discarded (fire-and-forget) unless its value
// is used, so V0014 fires when the statement is a `spawn` (through parens), is
// not inside a `scope`, and is not in value position.  This correctly flags a
// trailing spawn in a loop / `try` / `defer` body (whose value is thrown away)
// and a spawn in a non-trailing `if` branch, while exempting a spawn returned as
// a block's value (#5141) or joined by a `scope`.
func walkStmtForSpawn(ctx: in SpawnCtx, stmtValuePos: in Bool, st: in Statement): Unit {
  match st.kind {
    case SExpr(x) -> {
      if not ctx.inScope and isSpawnExprMc(x) {
        if not stmtValuePos {
          ctx.diag.add(
            errorDiagnostic(
              "V0014",
              "spawned task is discarded in '" + ctx.fnName + "': a `spawn` whose result is thrown away is fire-and-forget. " +
                "Run it inside a `scope { }`, which joins it at exit.",
              st.span
            )
          )
        } else {
          reportSpawnOutsideScopeMc(ctx, st.span)
        }
        // One diagnostic per spawn: walk only the operand, not the spawn itself.
        match spawnOperandMc(x) {
          case Some(operand) -> walkExprForSpawn(ctx, true, operand)
          case None -> walkExprForSpawn(ctx, stmtValuePos, x)
        }
      } else {
        // The if/match branches inside x inherit this statement's value position.
        walkExprForSpawn(ctx, stmtValuePos, x)
      }
    }
    case SLocal(binding) -> {
      match binding {
        case LBVal(_, _, init) -> walkExprForSpawn(ctx, true, init)
        case LBLet(_, _, init) -> walkExprForSpawn(ctx, true, init)
        case LBVar(_, _, initOpt) -> {
          match initOpt {
            case Some(init) -> walkExprForSpawn(ctx, true, init)
            case None -> {
            }
          }
        }
      }
    }
    case SAssign(t, _, v) -> {
      walkExprForSpawn(ctx, true, t)
      walkExprForSpawn(ctx, true, v)
    }
    case SReturn(valOpt) -> {
      match valOpt {
        case Some(v) -> walkExprForSpawn(ctx, true, v)
        case None -> {
        }
      }
    }
    case SThrow(x) -> walkExprForSpawn(ctx, true, x)
    case STry(body, catches, finally_) -> {
      // A `try`/`catch` produces the statement's value (the try body's value, or
      // a catch handler's on the exception path), so the try and catch bodies
      // inherit this statement's value position — a trailing spawn there is
      // returned, not discarded, when the `try` is in value position (#5148).
      // A `finally` body's value is always discarded.
      walkBlockForSpawn(ctx, stmtValuePos, body)
      var ci = 0
      while ci < catches.count {
        walkBlockForSpawn(ctx, stmtValuePos, catches[ci].body)
        ci = ci + 1
      }
      match finally_ {
        case Some(fb) -> walkBlockForSpawn(ctx, false, fb)
        case None -> {
        }
      }
    }
    case SDefer(body) -> walkBlockForSpawn(ctx, false, body)
    case SScope(_, body) -> {
      val scopeCtx = SpawnCtx(fnName = ctx.fnName, inScope = true, diag = ctx.diag)
      walkBlockForSpawn(scopeCtx, false, body)
    }
    case SFor(_, _, iter, body) -> {
      walkExprForSpawn(ctx, true, iter)
      walkBlockForSpawn(ctx, false, body)
    }
    case SWhile(_, cond, body) -> {
      walkExprForSpawn(ctx, true, cond)
      walkBlockForSpawn(ctx, false, body)
    }
    case SLoop(_, body) -> walkBlockForSpawn(ctx, false, body)
    case SInvariant(x) -> walkExprForSpawn(ctx, true, x)
    case SRule(l, r) -> {
      walkExprForSpawn(ctx, true, l)
      walkExprForSpawn(ctx, true, r)
    }
    case SBreak(_) -> {
    }
    case SContinue(_) -> {
    }
    case SItem(_) -> {
    }
  }
}

// `valuePos` = is this block's trailing value used?  It flows to the trailing
// statement only; every earlier statement is in statement position (its value
// is discarded — there is code after it).
func walkBlockForSpawn(ctx: in SpawnCtx, valuePos: in Bool, blk: in Block): Unit {
  var i = 0
  while i < blk.statements.count {
    val stmtValuePos = valuePos and i == blk.statements.count - 1
    walkStmtForSpawn(ctx, stmtValuePos, blk.statements[i])
    i = i + 1
  }
}

// A function / entry body is in value position (its trailing value is the
// return value).
func walkBodyForSpawn(ctx: in SpawnCtx, body: in FunctionBody): Unit {
  match body {
    case FBExpr(e) -> walkExprForSpawn(ctx, true, e)
    case FBBlock(blk) -> walkBlockForSpawn(ctx, true, blk)
  }
}

func checkFuncForSpawn(fn: in FunctionDecl, diag: in List[Diagnostic]): Unit {
  match fn.body {
    case None -> {
    }
    case Some(body) -> {
      val ctx = SpawnCtx(fnName = fn.name, inScope = false, diag = diag)
      walkBodyForSpawn(ctx, body)
    }
  }
}

func checkEntryForSpawn(entryDecl: in EntryDecl, diag: in List[Diagnostic]): Unit {
  val ctx = SpawnCtx(fnName = entryDecl.name, inScope = false, diag = diag)
  walkBodyForSpawn(ctx, entryDecl.body)
}

// An aspect `around` body is spliced into every matched function during
// weaving — which runs *after* mode checking and is never re-checked — so a
// discarded `spawn` in the advice must be caught here (#5158).  The advice
// body produces the wrapped call's result, so it is a value-position block.
func checkAspectForSpawn(decl: in AspectDecl, diag: in List[Diagnostic]): Unit {
  match decl.around {
    case Some(a) -> {
      val ctx = SpawnCtx(fnName = "aspect " + decl.name, inScope = false, diag = diag)
      walkBlockForSpawn(ctx, true, a.body)
    }
    case None -> {
    }
  }
}

func checkSpawnConsumption(file: in SourceFile, fileLevel: in VerificationLevel, diag: in List[Diagnostic]): Unit {
  // Proof-required functions already reject `spawn` outright (V0002); axiom
  // bodies are exempt from mode checks.  Skip both to avoid overlap.
  if vlIsAxiom(fileLevel) or vlIsProofRequired(fileLevel) {
    return
  }
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(fn) -> checkFuncForSpawn(fn, diag)
      case IRecord(decl) | IExposedRec(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case RMFunc(fn) -> checkFuncForSpawn(fn, diag)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case IInterface(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMFunc(fn) -> checkFuncForSpawn(fn, diag)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case IImpl(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMplFunc(fn) -> checkFuncForSpawn(fn, diag)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case IProtected(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case PMFunc(fn) -> checkFuncForSpawn(fn, diag)
            case PMEntry(entryDecl) -> checkEntryForSpawn(entryDecl, diag)
            case PMField(_) -> {
            }
            case PMInvariant(_) -> {
            }
          }
          mi = mi + 1
        }
      }
      case IAspect(decl) -> checkAspectForSpawn(decl, diag)
      case ITest(decl) -> {
        // A `test { }` body is executed by `lyric test`; its trailing value is
        // discarded, so a trailing spawn there is fire-and-forget (#5159).
        val ctx = SpawnCtx(fnName = "test " + decl.title, inScope = false, diag = diag)
        walkBlockForSpawn(ctx, false, decl.body)
      }
      case IProperty(decl) -> {
        val ctx = SpawnCtx(fnName = "property " + decl.title, inScope = false, diag = diag)
        walkBlockForSpawn(ctx, false, decl.body)
      }
      case IFixture(decl) -> {
        // A fixture's init is a value-position expression (it produces the
        // fixture value); a discarded spawn can still hide in a block within it.
        val ctx = SpawnCtx(fnName = "fixture " + decl.name, inScope = false, diag = diag)
        walkExprForSpawn(ctx, true, decl.init)
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §10c. V0015 — write to a non-`var` record field.
//
// docs/01-language-reference.md §2.4: a record field is immutable unless
// declared `var` (`FieldDecl.isMutable`).  The self-hosted parser has carried
// the flag since the field was added, but nothing consumed it — a write to a
// non-`var` field silently compiled.  This pass closes that hole for the two
// shapes the mode checker can resolve *without* a symbol table: a single-
// segment `var` local whose record type is declared in the same file (either
// via an explicit type annotation or inferred from an unqualified
// constructor call, `Foo(...)`, used as its initialiser), and an `inout`
// parameter whose declared type is likewise a same-file record (issue #1815
// part 2, follow-up to D-progress-706's part 1).
//
// Deliberately narrow (issue #1815 parts 1 and 2) to avoid false positives:
//   * `var` locals AND `inout` parameters are tracked as write-capable
//     record bindings, and the SAME rule applies to a write through either:
//     a write to a field genuinely marked `var` on the record is allowed; a
//     write to a NON-`var` field is V0015. Part 1 (D-progress-706) initially
//     excluded `inout` params entirely, because a naive "any write through
//     `inout` is suspect" rule collided with a pervasive stdlib idiom: a
//     cursor-style state record threaded through a chain of
//     `st: inout StateRecord` helpers that mutate a field directly, e.g.
//     `XmlState.pos` in Std.Xml (and the analogous compiler-internal
//     state-threading records — `Lyric.Lexer.LexerState`,
//     `Lyric.Parser.ParseState`, `Msil.Opcodes.MethodBody`,
//     `Jvm.Codegen.FuncCtx`, `Std.Yaml.YamlState`, …). That idiom is safe
//     exactly when the mutated field is `var` — tracking `inout` params
//     under the same var/non-var rule `checkFieldMutability` already applies
//     to locals lets the idiom keep compiling (once its mutated fields carry
//     `var`, see the per-record migration this issue's fix commit made)
//     while still catching a genuine non-`var`-field write through an
//     `inout` alias, the actual #1815 bug class. An immutable (`val`/`let`/
//     `in`) binding is likewise not tracked, so `r.field = x` through one is
//     simply not flagged here (a pre-existing, separate gap: mutating *any*
//     field through an immutable binding is unenforced today).
//   * Only records/exposed records declared in *this* file are indexed;
//     a field write through a type imported from another file or package is
//     not flagged (the mode checker has no cross-file symbol table). An
//     `inout` parameter whose declared type doesn't resolve to a same-file
//     record is simply not seeded as a write-capable binding — the same
//     "skip rather than guess" policy `fieldWriteTrackLocal` already applies
//     to `var` locals.
//   * `Rec(field = x)` construction is not a target of `SAssign`/`EAssign`
//     at all, so it can never trip this check.
//   * An unresolved field name (typo, or a field the type checker will
//     already reject) is silently skipped — never guessed at.
//
// Part 2a (emitter `initonly`/`ACC_FINAL` enforcement) and widening
// write-site tracking to method receivers under a non-`inout` mode are out
// of scope; see issue #6155 / #1815.
// ─────────────────────────────────────────────────────────────────────────────
// Top-level function param modes/names, by function name (first-wins across
// files/packages, matching every other "first registration wins" idiom in
// this compiler).  `Param.mode`/`Param.name` are available directly off the
// parsed AST, so no symbol table is needed.  Used only by §10d's whole-build
// audit (`scanCallArgsForUnsafeFieldWrites`) to recognise an `out`/`inout`
// call argument at a direct, unqualified call site.
record FieldWriteFuncSig {
  modes: List[ParamMode]
  names: List[String]
}

record FieldWriteCtx {
  diag: List[Diagnostic]
  recordFields: Map[String, Map[String, Bool]]
  locals: Map[String, String]
  // The enclosing record/protected type's name, when the body being walked is
  // a method/entry on that type (`None` for a top-level `func` or an aspect's
  // `around` advice, neither of which has an implicit `self`) — lets
  // `checkFieldWriteTarget` resolve an `self.field = …` write (#6181).
  selfType: Option[String] = None
  // #6596: accumulator for `computeFieldLockSafetyForBuild`'s whole-build
  // audit (see §10d below).  Every ordinary V0015-diagnostic invocation of
  // this walker (`checkImmutableFieldWrites`) passes a throwaway map here —
  // only the whole-build audit's own accumulator, threaded across every file
  // and every function it walks, actually matters.
  unsafeFieldNames: Map[String, Bool]
  // Top-level function signatures (param modes/names) collected across the
  // whole build, used ONLY by `scanCallArgsForUnsafeFieldWrites` (§10d) to
  // recognise an `out`/`inout` call argument.  Empty for an ordinary V0015
  // invocation (that pass never consults it).
  funcSigs: Map[String, FieldWriteFuncSig]
}

func fieldWriteSimpleTypeName(t: in TypeExpr): String {
  match t.kind {
    case TRef(path) -> if path.segments.count == 1 { path.segments[0] } else { "" }
    case TParen(inner) -> fieldWriteSimpleTypeName(inner)
    case _ -> ""
  }
}

// The type name of an unqualified constructor call (`Foo(...)`), used to
// infer a `var` local's record type when it carries no explicit annotation.
func fieldWriteCtorTypeName(e: in Expr): String {
  match e.kind {
    case ECall(fn, _) -> {
      match fn.kind {
        case EPath(path) -> if path.segments.count == 1 { path.segments[0] } else { "" }
        case _ -> ""
      }
    }
    case EParen(inner) -> fieldWriteCtorTypeName(inner)
    case _ -> ""
  }
}

// `foreign` is a `foreign record`: a C struct written in place through a writable place, whose fields
// carry no `var` (docs/01, the `var` fields paragraph); its writes are judged by T0180, so every field
// reads as writable here (#9536).
func recordFieldMutabilityMap(members: in List[RecordMember], foreign: in Bool): Map[String, Bool] {
  val m: Map[String, Bool] = newMap()
  var i = 0
  while i < members.count {
    match members[i] {
      // A field declared twice (T0001) keeps its first declaration's
      // mutability; the check never throws on it (#8341).
      case RMField(field) -> {
        if not m.containsKey(field.name) {
          m.add(field.name, field.isMutable or foreign)
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  m
}

// A protected type's `var`/`let`/plain field forms carry mutability directly
// on `PFVar`/`PFLet` (no shared `FieldDecl.isMutable`, unlike `PFImmutable`).
func protectedFieldMutabilityMap(members: in List[ProtectedMember]): Map[String, Bool] {
  val m: Map[String, Bool] = newMap()
  var i = 0
  while i < members.count {
    match members[i] {
      case PMField(pf) -> {
        val (fname, mutable) = match pf {
          case PFVar(name, _, _, _, _, _) -> (name, true)
          case PFLet(name, _, _, _, _, _) -> (name, false)
          case PFImmutable(field) -> (field.name, field.isMutable)
        }
        if not m.containsKey(fname) {
          m.add(fname, mutable)
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  m
}

func collectRecordFieldsOfFile(file: in SourceFile): Map[String, Map[String, Bool]] {
  val result: Map[String, Map[String, Bool]] = newMap()
  var i = 0
  while i < file.items.count {
    // A type declared twice (T0001) is checked as its first declaration;
    // the check never throws on it (#8341).
    match file.items[i].kind {
      case IRecord(decl) -> {
        if not result.containsKey(decl.name) {
          result.add(decl.name, recordFieldMutabilityMap(decl.members, decl.isForeign))
        }
      }
      case IExposedRec(decl) -> {
        if not result.containsKey(decl.name) {
          result.add(decl.name, recordFieldMutabilityMap(decl.members, false))
        }
      }
      case IProtected(decl) -> {
        if not result.containsKey(decl.name) {
          result.add(decl.name, protectedFieldMutabilityMap(decl.members))
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  result
}

// A saved copy of `ctx.locals` for scope-undo.  `ctx.locals` is a single
// flat map with no push/pop, so every scope boundary snapshots on entry and
// restores on exit (see `walkBlockForFieldWrite`).
record FieldWriteSnap {
  names: List[String]
  types: List[String]
}

func fieldWriteSnapshot(ctx: in FieldWriteCtx): FieldWriteSnap {
  val ns: List[String] = newList()
  val ts: List[String] = newList()
  for k in mapKeys(ctx.locals) {
    ns.add(k)
    match mapGet(ctx.locals, k) {
      case Some(v) -> ts.add(v)
      case None -> ts.add("")
    }
  }
  FieldWriteSnap(names = ns, types = ts)
}

func fieldWriteRestore(ctx: in FieldWriteCtx, snap: in FieldWriteSnap): Unit {
  val curKeys: List[String] = newList()
  for k2 in mapKeys(ctx.locals) {
    curKeys.add(k2)
  }
  var ri = 0
  while ri < curKeys.count {
    ctx.locals.remove(curKeys[ri])
    ri = ri + 1
  }
  var si = 0
  while si < snap.names.count {
    ctx.locals.add(snap.names[si], snap.types[si])
    si = si + 1
  }
}

// Drop any record-type mapping for `name`.  A binding that re-introduces
// `name` under a form we do NOT track as a write-capable record local (a
// `val`/`let`, a match-arm pattern bind, a lambda parameter, a for-loop
// variable) must still shadow a prior `var`-record mapping for that name, or a
// later `name.field = …` inside the new binding's scope is checked against the
// STALE record's field-mutability data — the #6185 false-positive/negative,
// the same bug class as #6157/#6166/#6167 but reached via a non-`var` binder.
func fieldWriteEvictName(ctx: in FieldWriteCtx, name: in String): Unit {
  if ctx.locals.containsKey(name) {
    ctx.locals.remove(name)
  }
}

// Collect every identifier a pattern binds into the value scope (so match-arm
// and for-loop binders can evict a shadowed `var`-record mapping for the arm /
// loop-body scope).  `PConstRef` names a compile-time constant, not a binder.
func fieldWriteCollectPatternNames(pat: in Pattern, acc: in List[String]): Unit {
  match pat.kind {
    case PBinding(name, inner) -> {
      acc.add(name)
      match inner {
        case Some(p) -> fieldWriteCollectPatternNames(p, acc)
        case None -> {
        }
      }
    }
    case PConstructor(_, args) -> {
      var i = 0
      while i < args.count {
        fieldWriteCollectPatternNames(args[i], acc)
        i = i + 1
      }
    }
    case PRecord(_, fields, _) -> {
      var i = 0
      while i < fields.count {
        match fields[i] {
          case RPFNamed(_, p, _) -> fieldWriteCollectPatternNames(p, acc)
          case RPFShort(nm, _) -> acc.add(nm)
        }
        i = i + 1
      }
    }
    case PTuple(pats) -> {
      var i = 0
      while i < pats.count {
        fieldWriteCollectPatternNames(pats[i], acc)
        i = i + 1
      }
    }
    case PParen(inner) -> fieldWriteCollectPatternNames(inner, acc)
    case PTypeTest(inner, _) -> fieldWriteCollectPatternNames(inner, acc)
    case POr(pats) -> {
      var i = 0
      while i < pats.count {
        fieldWriteCollectPatternNames(pats[i], acc)
        i = i + 1
      }
    }
    case PWildcard -> {
    }
    case PLiteral(_) -> {
    }
    case PRange(_, _, _, _) -> {
    }
    case PConstRef(_) -> {
    }
    case PError -> {
    }
  }
}

// Track `name` as a write-capable binding of record type `tn` when `tn`
// resolves (via an explicit annotation or a constructor-call initialiser) to
// a record declared in this file.
func fieldWriteTrackLocal(
  ctx: in FieldWriteCtx, name: in String, tyOpt: in Option[TypeExpr], initOpt: in Option[Expr]
): Unit {
  // Re-declaring a `var` local under `name` ALWAYS invalidates any prior
  // record-type mapping for it.  Evicting first, unconditionally, handles three
  // things at once:
  //   * `ctx.locals` is a single flat map with no scope push/pop, so two `var`
  //     locals with the same name reach here twice with the same key; an
  //     unguarded `Map.add` throws on the duplicate, crashing the mode checker
  //     on valid source (#6157).
  //   * If the NEW binding's type isn't a known in-file record — an imported
  //     record, an external type, a non-constructor initialiser, or no
  //     resolvable type — the old mapping must still go, or a later
  //     `name.field = …` is checked against the STALE record's
  //     field-mutability data, producing a false positive or false negative
  //     (#6167, same-block re-declaration — distinct from the cross-block
  //     leak #6166's snapshot/restore covers).
  // After eviction, re-add only when the new type resolves to an in-file
  // record.  The most-recent binding always wins, mirroring the same-name
  // shadow handling `allocSlot`/`N0100Ctx` already use.
  if ctx.locals.containsKey(name) {
    ctx.locals.remove(name)
  }
  var tn = ""
  match tyOpt {
    case Some(te) -> {
      tn = fieldWriteSimpleTypeName(te)
    }
    case None -> {
    }
  }
  if tn == "" {
    match initOpt {
      case Some(e) -> {
        tn = fieldWriteCtorTypeName(e)
      }
      case None -> {
      }
    }
  }
  if tn != "" {
    match mapGet(ctx.recordFields, tn) {
      case Some(_) -> {
        ctx.locals.add(name, tn)
      }
      case None -> {
      }
    }
  }
}

// Shared V0015 lookup/report for a `recv.field = …` write once `recordName`
// (the receiver's resolved record/protected type) and `fieldName` are known.
// `displayRecv` is the receiver text for the diagnostic message ("self" or the
// local's name) — cosmetic only.
func checkFieldMutability(
  ctx: in FieldWriteCtx,
  recordName: in String,
  fieldName: in String,
  displayRecv: in String,
  span: in Span,
): Unit {
  match mapGet(ctx.recordFields, recordName) {
    case Some(fieldsMap) -> {
      match mapGet(fieldsMap, fieldName) {
        case Some(isMut) -> {
          if not isMut {
            ctx.diag.add(
              errorDiagnostic(
                "V0015",
                "cannot reassign immutable field '" + displayRecv + "." + fieldName + "'; declare it `var " + fieldName +
                  "` on record '" +
                  recordName +
                  "' to allow mutation",
                span
              )
            )
            // The lock-safety side effect must NOT depend on whether the
            // caller intends to surface the V0015 diagnostic:
            // `computeFieldLockSafetyForBuild` (#6596) passes a throwaway
            // `discardedDiag` list here (real diagnostics come from the
            // separate `checkImmutableFieldWrites` pass), but a real,
            // non-`var` write through a tracked local — a `var`-record local
            // OR an `inout` parameter, both seeded by `fieldWriteSeedParams`
            // against the whole-build merged `recordFields` map, so this
            // fires for cross-file `inout` write-backs too (#6653) — still
            // means codegen must not lock the field `initonly`/`ACC_FINAL`.
            markFieldNameUnsafeToLock(ctx.unsafeFieldNames, fieldName)
          }
        }
        case None -> {
        }
      }
    }
    case None -> {
    }
  }
}

func checkFieldWriteTarget(ctx: in FieldWriteCtx, target: in Expr): Unit {
  match target.kind {
    case EMember(recv, fieldName) -> {
      match recv.kind {
        case EPath(path) -> {
          if path.segments.count == 1 {
            match mapGet(ctx.locals, path.segments[0]) {
              case Some(recordName) -> checkFieldMutability(ctx, recordName, fieldName, path.segments[0], target.span)
              // #6596: not a tracked `var`-record local — a `val`/`let`-bound
              // receiver (`val r = Rec(...); r.f = 2`) or a plain parameter,
              // neither of which V0015 resolves.  Unresolved, so conservatively
              // unsafe to lock: codegen cannot tell whether this write targets a
              // `var` field (fine) or a non-`var` one (should have been V0015).
              case None -> markFieldNameUnsafeToLock(ctx.unsafeFieldNames, fieldName)
            }
          } else {
            // A qualified multi-segment path receiver (`Pkg.Type.field`, or a
            // module-level static value being field-accessed) — not a shape
            // V0015 resolves either; conservatively unsafe (#6596).
            markFieldNameUnsafeToLock(ctx.unsafeFieldNames, fieldName)
          }
        }
        // `self.field = …` inside a method/entry on a known enclosing type
        // (#6181).  Unlike a bare `field = …` implicit-self write (deliberately
        // NOT handled here — see the note below), `self` is a keyword, never a
        // shadowable local name, so this receiver is unambiguous.
        case ESelf -> {
          if isImplicitSelf(recv) {
            // A bare field write the middle end spelled `self.<field>`
            // (#8264): V0015 never checked it, so it is unsafe to lock, as
            // the bare `EPath` arm below decides.
            markFieldNameUnsafeToLock(ctx.unsafeFieldNames, fieldName)
          } else {
            match ctx.selfType {
              case Some(recordName) -> checkFieldMutability(ctx, recordName, fieldName, "self", target.span)
              case None -> markFieldNameUnsafeToLock(ctx.unsafeFieldNames, fieldName)
            }
          }
        }
        // #6596: any other receiver shape — a nested chain (`c.inner.n = 1`),
        // an index expression, a call result, etc. — is exactly the "unchecked
        // shape" this pass exists to catch.  Unconditionally unsafe: codegen
        // has no way to know whether `fieldName` is `var` on whatever type this
        // receiver resolves to.
        case _ -> markFieldNameUnsafeToLock(ctx.unsafeFieldNames, fieldName)
      }
    }
    // A bare (non-`EMember`) single-segment assignment target that isn't a
    // tracked `var`-record local, inside a method/entry with a known `self`
    // type, MIGHT be a bare implicit-self field write (`total = 0` meaning
    // `self.total = 0`) — genuinely ambiguous with an ordinary local
    // reassignment from this pass's data alone (see the existing note below),
    // but for LOCK-SAFETY (unlike the V0015 diagnostic) ambiguity must resolve
    // to "unsafe", not "skip" (#6596).
    case EPath(path) -> {
      if path.segments.count == 1 and not ctx.locals.containsKey(path.segments[0]) {
        match ctx.selfType {
          case Some(_) -> markFieldNameUnsafeToLock(ctx.unsafeFieldNames, path.segments[0])
          case None -> {
          }
        }
      }
    }
    // V0015 itself still does not diagnose a bare implicit-self write as a
    // distinct error (see the comment on the `EPath` arm above) — only the
    // §10d lock-safety consequence is handled there.  Any other target shape
    // (indexing, etc.) is not a field write at all.
    case _ -> {
    }
  }
}

func walkExprForFieldWrite(ctx: in FieldWriteCtx, e: in Expr): Unit {
  match e.kind {
    case EAssign(t, _, v) -> {
      checkFieldWriteTarget(ctx, t)
      walkExprForFieldWrite(ctx, t)
      walkExprForFieldWrite(ctx, v)
    }
    case EAwait(inner) -> walkExprForFieldWrite(ctx, inner)
    case EYield(inner) -> walkExprForFieldWrite(ctx, inner)
    case ESpawn(inner) -> walkExprForFieldWrite(ctx, inner)
    case ETry(inner) -> walkExprForFieldWrite(ctx, inner)
    case EOld(inner) -> walkExprForFieldWrite(ctx, inner)
    case EPropagate(inner) -> walkExprForFieldWrite(ctx, inner)
    case EParen(inner) -> walkExprForFieldWrite(ctx, inner)
    case ETuple(exprs) -> {
      var i = 0
      while i < exprs.count {
        walkExprForFieldWrite(ctx, exprs[i])
        i = i + 1
      }
    }
    case EList(exprs) -> {
      var i = 0
      while i < exprs.count {
        walkExprForFieldWrite(ctx, exprs[i])
        i = i + 1
      }
    }
    case EIf(cond, thenB, elseOpt, _) -> {
      walkExprForFieldWrite(ctx, cond)
      walkEobForFieldWrite(ctx, thenB)
      match elseOpt {
        case Some(eb) -> walkEobForFieldWrite(ctx, eb)
        case None -> {
        }
      }
    }
    case EMatch(scrutinee, arms) -> {
      walkExprForFieldWrite(ctx, scrutinee)
      var ai = 0
      while ai < arms.count {
        val arm = arms[ai]
        // The arm's pattern binds names scoped to its guard and body; evict
        // any shadowed `var`-record mapping for the arm's duration (#6185).
        val armNames: List[String] = newList()
        fieldWriteCollectPatternNames(arm.pattern, armNames)
        val snap = fieldWriteSnapshot(ctx)
        var ei = 0
        while ei < armNames.count {
          fieldWriteEvictName(ctx, armNames[ei])
          ei = ei + 1
        }
        match arm.guard {
          case Some(g) -> walkExprForFieldWrite(ctx, g)
          case None -> {
          }
        }
        walkEobForFieldWrite(ctx, arm.body)
        fieldWriteRestore(ctx, snap)
        ai = ai + 1
      }
    }
    case EForall(_, whereOpt, body, _) -> {
      walkExprForFieldWrite(ctx, body)
      match whereOpt {
        case Some(w) -> walkExprForFieldWrite(ctx, w)
        case None -> {
        }
      }
    }
    case EExists(_, whereOpt, body, _) -> {
      walkExprForFieldWrite(ctx, body)
      match whereOpt {
        case Some(w) -> walkExprForFieldWrite(ctx, w)
        case None -> {
        }
      }
    }
    case ETypeApp(fn, _) -> walkExprForFieldWrite(ctx, fn)
    case EIndex(recv, indices) -> {
      walkExprForFieldWrite(ctx, recv)
      var i = 0
      while i < indices.count {
        walkExprForFieldWrite(ctx, indices[i])
        i = i + 1
      }
    }
    case EMember(recv, _) -> walkExprForFieldWrite(ctx, recv)
    case EPrefix(_, x) -> walkExprForFieldWrite(ctx, x)
    case EBinop(_, l, r) -> {
      walkExprForFieldWrite(ctx, l)
      walkExprForFieldWrite(ctx, r)
    }
    case ECall(fn, args) -> {
      // #6596: a call argument that is a field access MIGHT be an `out`/
      // `inout` write-back (`bump(c.pos)`) — see §10d.
      scanCallArgsForUnsafeFieldWrites(ctx, fn, args)
      walkExprForFieldWrite(ctx, fn)
      var ai = 0
      while ai < args.count {
        match args[ai] {
          case CANamed(_, v, _) -> walkExprForFieldWrite(ctx, v)
          case CAPositional(v) -> walkExprForFieldWrite(ctx, v)
        }
        ai = ai + 1
      }
    }
    case EBlock(blk) -> walkBlockForFieldWrite(ctx, blk)
    case EUnsafe(blk) -> walkBlockForFieldWrite(ctx, blk)
    case ELambda(lambdaParams, body) -> {
      // Lambda parameters shadow enclosing names inside the body (#6185).
      val lamNames: List[String] = newList()
      var li = 0
      while li < lambdaParams.count {
        lamNames.add(lambdaParams[li].name)
        li = li + 1
      }
      walkBlockForFieldWriteEvicting(ctx, body, lamNames)
    }
    case EInterpolated(segs) -> {
      var si = 0
      while si < segs.count {
        match segs[si] {
          case ISExpr(x) -> walkExprForFieldWrite(ctx, x)
          case ISText(_, _) -> {
          }
        }
        si = si + 1
      }
    }
    case ERange(bound) -> {
      match bound {
        case RBClosed(lo, hi) -> {
          walkExprForFieldWrite(ctx, lo)
          walkExprForFieldWrite(ctx, hi)
        }
        case RBHalfOpen(lo, hi, _) -> {
          walkExprForFieldWrite(ctx, lo)
          walkExprForFieldWrite(ctx, hi)
        }
        case RBLowerOpen(hi) -> walkExprForFieldWrite(ctx, hi)
        case RBUpperOpen(lo) -> walkExprForFieldWrite(ctx, lo)
      }
    }
    case ELiteral(_) -> {
    }
    case EPath(_) -> {
    }
    case ESelf -> {
    }
    case EResult -> {
    }
    case EError -> {
    }
  }
}

func walkEobForFieldWrite(ctx: in FieldWriteCtx, eob: in ExprOrBlock): Unit {
  match eob {
    case EOBExpr(e) -> walkExprForFieldWrite(ctx, e)
    case EOBBlock(blk) -> walkBlockForFieldWrite(ctx, blk)
  }
}

func walkStmtForFieldWrite(ctx: in FieldWriteCtx, st: in Statement): Unit {
  match st.kind {
    case SLocal(binding) -> {
      match binding {
        case LBVal(pat, _, init) -> {
          walkExprForFieldWrite(ctx, init)
          // A `val` re-binding shadows any prior `var`-record mapping for the
          // names its pattern binds (#6185); `val` locals are not tracked as
          // write-capable, so just evict.  `LBVal` binds a full pattern
          // (destructuring), so collect every bound name.
          val valNames: List[String] = newList()
          fieldWriteCollectPatternNames(pat, valNames)
          var vi = 0
          while vi < valNames.count {
            fieldWriteEvictName(ctx, valNames[vi])
            vi = vi + 1
          }
        }
        case LBLet(name, _, init) -> {
          walkExprForFieldWrite(ctx, init)
          fieldWriteEvictName(ctx, name)
        }
        case LBVar(name, tyOpt, initOpt) -> {
          match initOpt {
            case Some(init) -> walkExprForFieldWrite(ctx, init)
            case None -> {
            }
          }
          fieldWriteTrackLocal(ctx, name, tyOpt, initOpt)
        }
      }
    }
    case SAssign(t, _, v) -> {
      checkFieldWriteTarget(ctx, t)
      walkExprForFieldWrite(ctx, t)
      walkExprForFieldWrite(ctx, v)
    }
    case SReturn(valOpt) -> {
      match valOpt {
        case Some(v) -> walkExprForFieldWrite(ctx, v)
        case None -> {
        }
      }
    }
    case SThrow(x) -> walkExprForFieldWrite(ctx, x)
    case STry(body, catches, finally_) -> {
      walkBlockForFieldWrite(ctx, body)
      var ci = 0
      while ci < catches.count {
        // `catch Type as name` binds `name` scoped to the catch body; evict
        // any shadowed `var`-record mapping for that scope (#6194, the
        // remaining #6185 binder shape).
        val catchNames: List[String] = newList()
        match catches[ci].bindName {
          case Some(nm) -> catchNames.add(nm)
          case None -> {
          }
        }
        walkBlockForFieldWriteEvicting(ctx, catches[ci].body, catchNames)
        ci = ci + 1
      }
      match finally_ {
        case Some(fb) -> walkBlockForFieldWrite(ctx, fb)
        case None -> {
        }
      }
    }
    case SDefer(body) -> walkBlockForFieldWrite(ctx, body)
    case SScope(_, body) -> walkBlockForFieldWrite(ctx, body)
    case SFor(_, pat, iter, body) -> {
      walkExprForFieldWrite(ctx, iter)
      // The loop pattern binds names scoped to the body (#6185).
      val forNames: List[String] = newList()
      fieldWriteCollectPatternNames(pat, forNames)
      walkBlockForFieldWriteEvicting(ctx, body, forNames)
    }
    case SWhile(_, cond, body) -> {
      walkExprForFieldWrite(ctx, cond)
      walkBlockForFieldWrite(ctx, body)
    }
    case SLoop(_, body) -> walkBlockForFieldWrite(ctx, body)
    case SExpr(x) -> walkExprForFieldWrite(ctx, x)
    case SInvariant(x) -> walkExprForFieldWrite(ctx, x)
    case SRule(l, r) -> {
      walkExprForFieldWrite(ctx, l)
      walkExprForFieldWrite(ctx, r)
    }
    case SBreak(_) -> {
    }
    case SContinue(_) -> {
    }
    case SItem(_) -> {
    }
  }
}

func walkBlockForFieldWrite(ctx: in FieldWriteCtx, blk: in Block): Unit {
  walkBlockForFieldWriteEvicting(ctx, blk, newList())
}

func walkBlockForFieldWriteEvicting(ctx: in FieldWriteCtx, blk: in Block, evictNames: in List[String]): Unit {
  // Scope-undo (#6166): `ctx.locals` is a single flat map with no scope
  // push/pop, so a `var` record local declared inside this block would leak
  // its record-type binding to the enclosing scope after the block ends — a
  // same-named outer local (or a later same-named local of a DIFFERENT record
  // type) would then be checked against this block's stale type, causing
  // V0015 false negatives and false positives.  Snapshot the map on entry and
  // restore it on exit (the field-write analog of `Jvm.Codegen.allocSlot`'s
  // scope-undo log).  Every `{ }` block is a lexical scope, and every
  // scope-introducing construct (if/else, match arm, loop/try/scope body,
  // block expression) routes through here, so this is the single correct
  // choke point.
  val snap = fieldWriteSnapshot(ctx)
  // Names this scope re-binds via a non-`var` binder (match-arm pattern,
  // lambda param, for-loop variable) shadow any outer `var`-record mapping for
  // the duration of the scope (#6185); the restore below puts the outer
  // mapping back on exit.
  var ei = 0
  while ei < evictNames.count {
    fieldWriteEvictName(ctx, evictNames[ei])
    ei = ei + 1
  }
  var i = 0
  while i < blk.statements.count {
    walkStmtForFieldWrite(ctx, blk.statements[i])
    i = i + 1
  }
  fieldWriteRestore(ctx, snap)
}

// Seed `ctx.locals` with each `inout` parameter whose declared type resolves
// (via `fieldWriteSimpleTypeName`) to a record/exposed-record/protected type
// declared in this file — extending write-capable-binding tracking from
// `var` locals (`fieldWriteTrackLocal`) to `inout` params (issue #1815 part
// 2). An `in`/`out`-mode param, or an `inout` param whose type doesn't
// resolve to a same-file record, is left untracked: `checkFieldMutability`
// only ever fires for names present in `ctx.locals`, so no seeding means no
// diagnostic, mirroring the existing unresolved-type skip for `var` locals.
func fieldWriteSeedParams(ctx: in FieldWriteCtx, params: in List[Param]): Unit {
  var i = 0
  while i < params.count {
    val p = params[i]
    match p.mode {
      case PMInout -> {
        val tn = fieldWriteSimpleTypeName(p.ty)
        if tn != "" {
          match mapGet(ctx.recordFields, tn) {
            case Some(_) -> {
              // `ctx.locals` is a single flat map with no scope push/pop
              // (see `fieldWriteTrackLocal`'s doc comment above): two
              // `inout` params can't share a name in valid source, but an
              // unguarded `Map.add` still throws instead of producing a
              // diagnostic when they do (#6157's crash class, #6726).
              if ctx.locals.containsKey(p.name) {
                ctx.locals.remove(p.name)
              }
              ctx.locals.add(p.name, tn)
            }
            case None -> {
            }
          }
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

// `var` locals AND `inout` parameters whose type resolves to a same-file
// record are tracked as write-capable record bindings, under one shared
// rule: a write to a field marked `var` on the record is allowed through
// either binding shape; a write to a non-`var` field is V0015 through
// either. This is deliberately narrower than "every write reachable through
// any binding" — see the pass header comment above for why `inout` needed a
// var/non-var-aware rule (not blanket exclusion) to coexist with the
// stdlib's cursor-style `st: inout StateRecord` idiom.
func checkFuncBodyForFieldWrite(
  recordFields: in Map[String, Map[String, Bool]],
  diag: in List[Diagnostic],
  params: in List[Param],
  body: in FunctionBody,
  selfType: in Option[String],
  unsafeFieldNames: in Map[String, Bool],
  funcSigs: in Map[String, FieldWriteFuncSig],
): Unit {
  val locals: Map[String, String] = newMap()
  val ctx = FieldWriteCtx(
    diag = diag,
    recordFields = recordFields,
    locals = locals,
    selfType = selfType,
    unsafeFieldNames = unsafeFieldNames,
    funcSigs = funcSigs
  )
  fieldWriteSeedParams(ctx, params)
  match body {
    case FBExpr(e) -> walkExprForFieldWrite(ctx, e)
    case FBBlock(blk) -> walkBlockForFieldWrite(ctx, blk)
  }
}

func checkFuncForFieldWrite(
  recordFields: in Map[String, Map[String, Bool]],
  diag: in List[Diagnostic],
  fn: in FunctionDecl,
  selfType: in Option[String],
  unsafeFieldNames: in Map[String, Bool],
  funcSigs: in Map[String, FieldWriteFuncSig],
): Unit {
  match fn.body {
    case None -> {
    }
    case Some(body) -> checkFuncBodyForFieldWrite(
      recordFields,
      diag,
      fn.params,
      body,
      selfType,
      unsafeFieldNames,
      funcSigs
    )
  }
}

// `EntryDecl.body` (unlike `FunctionDecl.body`) is a non-optional
// `FunctionBody` — a protected type's `entry` members always have a body.
func checkEntryForFieldWrite(
  recordFields: in Map[String, Map[String, Bool]],
  diag: in List[Diagnostic],
  entry: in EntryDecl,
  selfType: in Option[String],
  unsafeFieldNames: in Map[String, Bool],
  funcSigs: in Map[String, FieldWriteFuncSig],
): Unit {
  checkFuncBodyForFieldWrite(recordFields, diag, entry.params, entry.body, selfType, unsafeFieldNames, funcSigs)
}

// Shared item-level traversal for BOTH the per-file V0015 diagnostic pass
// (`checkImmutableFieldWrites`) and the whole-build lock-safety audit
// (`computeFieldLockSafetyForBuild`, §10d below) — the two differ only in
// what `diag`/`unsafeFieldNames`/`funcSigs` accumulate into, not in which
// bodies get walked.
func walkFileForFieldWriteChecks(
  file: in SourceFile,
  recordFields: in Map[String, Map[String, Bool]],
  diag: in List[Diagnostic],
  unsafeFieldNames: in Map[String, Bool],
  funcSigs: in Map[String, FieldWriteFuncSig],
): Unit {
  val noSelf: Option[String] = None
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(fn) -> checkFuncForFieldWrite(recordFields, diag, fn, noSelf, unsafeFieldNames, funcSigs)
      case IRecord(decl) | IExposedRec(decl) -> {
        val selfTy = Some(value = decl.name)
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case RMFunc(fn) -> checkFuncForFieldWrite(recordFields, diag, fn, selfTy, unsafeFieldNames, funcSigs)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      // #6641: `IMFunc`'s `FunctionDecl.body` carries an interface DEFAULT
      // method's real body (a body-less `IMSig` signature has no such body
      // to walk).  `Self` isn't a known in-file record here — whichever type
      // implements the interface supplies the concrete receiver — so this
      // passes `noSelf` exactly like the top-level `IFunc` arm above: an
      // unresolved `self.field = …` inside a default method then falls
      // through `checkFieldWriteTarget`'s `ESelf` / `None`-`selfType` arm,
      // which conservatively marks the field name unsafe-to-lock rather than
      // silently doing nothing (mirrors `checkSpawnConsumption`'s own
      // `IInterface` arm a few hundred lines above, the established pattern
      // for walking interface default-method bodies in this file).
      case IInterface(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMFunc(fn) -> checkFuncForFieldWrite(recordFields, diag, fn, noSelf, unsafeFieldNames, funcSigs)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case IImpl(decl) -> {
        val implTypeName = fieldWriteSimpleTypeName(decl.target)
        val selfTy: Option[String] = if implTypeName == "" { None } else { Some(value = implTypeName) }
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMplFunc(fn) -> checkFuncForFieldWrite(recordFields, diag, fn, selfTy, unsafeFieldNames, funcSigs)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case IProtected(decl) -> {
        val selfTy = Some(value = decl.name)
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case PMFunc(fn) -> checkFuncForFieldWrite(recordFields, diag, fn, selfTy, unsafeFieldNames, funcSigs)
            case PMEntry(entryDecl) -> checkEntryForFieldWrite(
              recordFields,
              diag,
              entryDecl,
              selfTy,
              unsafeFieldNames,
              funcSigs
            )
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case IAspect(decl) -> {
        // `around` advice's body is a plain `Block` (no enclosing function/
        // record — an aspect is not a method, hence `None` for `selfType`).
        // Wrapping it as `FBBlock` reuses `checkFuncBodyForFieldWrite` like
        // every other arm above, instead of hand-building a `FieldWriteCtx`.
        // The rest of `AspectDecl` (matchers, contracts, `config` fields)
        // carries no executable body.
        val noSelfForAspect: Option[String] = None
        val noParamsForAspect: List[Param] = newList()
        match decl.around {
          case Some(around) -> checkFuncBodyForFieldWrite(
            recordFields,
            diag,
            noParamsForAspect,
            FBBlock(block = around.body),
            noSelfForAspect,
            unsafeFieldNames,
            funcSigs
          )
          case None -> ()
        }
      }
      // #6641: a `@test_module` file's `test "..." { … }` body executes as
      // real code once `Lyric.TestSynth` rewrites it into a synthesised
      // `func` — but this walker also runs (via `checkImmutableFieldWrites`)
      // on a file's RAW, pre-synthesis AST, where the body is still an
      // `ITest` item rather than an `IFunc`.  No enclosing function/record
      // (`noSelf`) and no parameters, same shape as the `IAspect` arm above;
      // mirrors `checkSpawnConsumption`'s own `ITest` arm for the same file's
      // analogous whole-file walk.
      case ITest(decl) -> {
        val noSelfForTest: Option[String] = None
        val noParamsForTest: List[Param] = newList()
        checkFuncBodyForFieldWrite(
          recordFields,
          diag,
          noParamsForTest,
          FBBlock(block = decl.body),
          noSelfForTest,
          unsafeFieldNames,
          funcSigs
        )
      }
      // #6680: a `property "..." forAll ... { … }` block's `body: Block`
      // executes as real code at proof/property-check time, exactly like a
      // `test { }` block above; mirrors `checkSpawnConsumption`'s own
      // `IProperty` arm for the same file's analogous whole-file walk.
      case IProperty(decl) -> {
        val noSelfForProperty: Option[String] = None
        val noParamsForProperty: List[Param] = newList()
        checkFuncBodyForFieldWrite(
          recordFields,
          diag,
          noParamsForProperty,
          FBBlock(block = decl.body),
          noSelfForProperty,
          unsafeFieldNames,
          funcSigs
        )
      }
      // #6680: a `fixture name = expr` declaration's `init: Expr` runs once
      // per test that consumes it — a value-position expression (unlike
      // `ITest`/`IProperty`'s `Block` bodies), so it is wrapped as `FBExpr`
      // rather than `FBBlock`.  Mirrors `checkSpawnConsumption`'s own
      // `IFixture` arm.  `Lyric.TestSynth` later rewrites this same
      // declaration into a module-level `val` (a source-text splice, not an
      // AST transform) before `lyric test` compiles the synthesised file —
      // the `IVal`/`IConst` arms below cover that post-synthesis shape.
      case IFixture(decl) -> {
        val noSelfForFixture: Option[String] = None
        val noParamsForFixture: List[Param] = newList()
        checkFuncBodyForFieldWrite(
          recordFields,
          diag,
          noParamsForFixture,
          FBExpr(expr = decl.init),
          noSelfForFixture,
          unsafeFieldNames,
          funcSigs
        )
      }
      // #6680: a module-level `val`/`const` initialiser is an executed
      // value-position `Expr` just like `IFixture.init` above — most
      // directly relevant as the shape `Lyric.TestSynth` rewrites a
      // `fixture` declaration into, but this is a general gap: ANY
      // module-level `val`/`const` initialiser was previously invisible to
      // both the V0015 diagnostic pass and the whole-build lock-safety
      // audit.
      case IVal(decl) -> {
        val noSelfForVal: Option[String] = None
        val noParamsForVal: List[Param] = newList()
        checkFuncBodyForFieldWrite(
          recordFields,
          diag,
          noParamsForVal,
          FBExpr(expr = decl.init),
          noSelfForVal,
          unsafeFieldNames,
          funcSigs
        )
      }
      case IConst(decl) -> {
        val noSelfForConst: Option[String] = None
        val noParamsForConst: List[Param] = newList()
        checkFuncBodyForFieldWrite(
          recordFields,
          diag,
          noParamsForConst,
          FBExpr(expr = decl.init),
          noSelfForConst,
          unsafeFieldNames,
          funcSigs
        )
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

func checkImmutableFieldWrites(file: in SourceFile, diag: in List[Diagnostic]): Unit {
  val recordFields = collectRecordFieldsOfFile(file)
  if mapIsEmpty(recordFields) {
    return
  }
  // Diagnostics-only invocation: neither of these is consulted for the V0015
  // report itself, only by the whole-build audit below.
  val unusedUnsafe: Map[String, Bool] = newMap()
  val unusedSigs: Map[String, FieldWriteFuncSig] = newMap()
  walkFileForFieldWriteChecks(file, recordFields, diag, unusedUnsafe, unusedSigs)
}

// ─────────────────────────────────────────────────────────────────────────────
// §10d. Whole-build field-write lock-safety audit (#6596).
//
// V0015 above (and `checkImmutableFieldWrites`'s per-file diagnostic pass)
// resolves only a same-file write through a `var` local or `self` receiver.
// Every other write shape — a nested field-access chain (`c.inner.n = 1`), a
// write through a `val`-bound receiver, or a field passed as an `out`/
// `inout` call argument (`bump(c.pos)`) — falls through UNCHECKED at the
// mode-checker level.  Before this pass existed, the MSIL/JVM emitters
// nonetheless marked every non-`var` field `initonly`/`ACC_FINAL`
// unconditionally: an unchecked write then either produced IL that CoreCLR
// silently tolerates at runtime despite failing static verification (MSIL)
// or threw `IllegalAccessError` (JVM) — a silent cross-target divergence for
// identical source, and a hard crash on JVM.
//
// This pass computes, by bare field NAME (not per-record — see below), the
// set of field names that appear ANYWHERE in the build through one of the
// unchecked shapes above, so `Msil.Codegen.lowerRecordMsil` /
// `Jvm.Codegen.lowerRecord` can skip `initonly`/`ACC_FINAL` for those fields
// specifically while still locking every field V0015's existing coverage can
// vouch for.  A field that never appears as a write target at all — the
// common case for most `val`-only records — is safe to lock unconditionally:
// there is no write site to have missed.
//
// Deliberately NAME-keyed, not (record, field)-keyed: resolving the nested
// chain's own type precisely (e.g. what `c.inner` resolves to, to know
// exactly which record's field is at risk) needs the same cross-file symbol
// table V0015 itself lacks.  Keying by bare name is coarser — a write to
// `SomeOtherRecord.pos` anywhere in the build also blocks locking
// `Cursor.pos` — but it is never UNSOUND, only occasionally more
// conservative than a fully-precise per-record analysis would be.  The same
// reasoning applies to `scanCallArgsForUnsafeFieldWrites`: an argument whose
// callee can't be resolved to a known, direct, single-segment function call
// (a method call, a UFCS call, a call through a lambda/function value) is
// conservatively treated as a possible write-back, even though most such
// calls pass the field by value.
//
// Scope: this runs once across every file the current build compiles
// together — for a single-file build that is just the one file (the
// `computeFieldLockSafetyForBuild([file])` degenerate case), and for a
// multi-package build it is every package's parsed source, since the
// self-hosted MSIL/JVM bridges hold the woven AST for every in-build package
// before per-package codegen runs.  A record imported from a SEPARATELY
// published/restored dependency — a different `lyric.toml` package compiled
// in an earlier, disconnected `lyric build` invocation — is outside what
// this pass (or any same-invocation static analysis) can see; that residual
// gap is the same one V0015 itself already discloses for cross-file writes
// in general (§10c above).
// ─────────────────────────────────────────────────────────────────────────────
func markFieldNameUnsafeToLock(unsafeSet: in Map[String, Bool], fieldName: in String): Unit {
  if not unsafeSet.containsKey(fieldName) {
    unsafeSet.add(fieldName, true)
  }
}

// #6679: `sigs` is merged across every file/package in the build, keyed by
// BARE function name (no cross-file symbol table exists to qualify it —
// same limitation `recordFields` has, see #6682 below).  Two different
// packages declaring a same-named top-level function with different by-ref
// parameter modes (e.g. one `in`, one `inout`) means an unqualified call
// site (`scanCallArgsForUnsafeFieldWrites`) can't tell which declaration it
// actually resolves to.  Silently keeping the first-registered signature
// (the old behaviour) risked checking a call against the WRONG one:
// `callArgIsByrefMode` could report an argument safe (`in`) when the call
// really resolves to the `inout` declaration, letting a genuine write-back
// through unmarked.  `ambiguousNames` poisons any bare name seen more than
// once: `sigs` never carries an entry for it (removed on the second
// sighting, never re-added on a third+), so `scanCallArgsForUnsafeFieldWrites`
// falls through its existing `sigOpt == None` branch, which already treats
// an unresolved callee conservatively as unsafe.
func collectFuncSigsOfFile(
  file: in SourceFile,
  sigs: in Map[String, FieldWriteFuncSig],
  ambiguousNames: in Map[String, Bool],
): Unit {
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(fn) -> {
        if ambiguousNames.containsKey(fn.name) {
          // Already poisoned by an earlier file in this build; `sigs` never
          // holds an entry for it, so there is nothing to update here.
        } else if sigs.containsKey(fn.name) {
          sigs.remove(fn.name)
          ambiguousNames.add(fn.name, true)
        } else {
          val ms: List[ParamMode] = newList()
          val ns: List[String] = newList()
          var pi = 0
          while pi < fn.params.count {
            ms.add(fn.params[pi].mode)
            ns.add(fn.params[pi].name)
            pi = pi + 1
          }
          sigs.add(fn.name, FieldWriteFuncSig(modes = ms, names = ns))
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

// `sig`'s parameter bound by a POSITIONAL argument at `argIdx` (`argName ==
// ""`) or a NAMED argument `argName`: is that parameter `out`/`inout`?
// Anything this can't resolve precisely — an out-of-range positional index,
// or a named arg matching no declared parameter — reports `true` (unsafe),
// so imprecision here only ever makes the audit MORE conservative.
func callArgIsByrefMode(sig: in FieldWriteFuncSig, argIdx: in Int, argName: in String): Bool {
  if argName == "" {
    if argIdx < 0 or argIdx >= sig.modes.count {
      true
    } else {
      match sig.modes[argIdx] {
        case PMOut -> true
        case PMInout -> true
        case PMIn -> false
      }
    }
  } else {
    var pi = 0
    var isByref = true
    while pi < sig.names.count {
      if sig.names[pi] == argName {
        isByref = match sig.modes[pi] { case PMOut -> true; case PMInout -> true; case PMIn -> false }
      }
      pi = pi + 1
    }
    isByref
  }
}

// The bare field name at the end of an (optionally parenthesised) member
// access, for a call argument that MIGHT be a field write-back target
// (`bump(c.pos)`).  `None` for anything else — not a field access at all.
func fieldWriteArgTargetName(e: in Expr): Option[String] {
  match e.kind {
    case EMember(_, fieldName) -> Some(value = fieldName)
    case EParen(inner) -> fieldWriteArgTargetName(inner)
    case _ -> None
  }
}

func scanCallArgsForUnsafeFieldWrites(ctx: in FieldWriteCtx, fn: in Expr, args: in List[CallArg]): Unit {
  var directName = ""
  match fn.kind {
    case EPath(path) -> {
      if path.segments.count == 1 {
        directName = path.segments[0]
      }
    }
    case _ -> {
    }
  }
  val sigOpt: Option[FieldWriteFuncSig] = if directName == "" { None } else { mapGet(ctx.funcSigs, directName) }
  var ai = 0
  while ai < args.count {
    match args[ai] {
      case CAPositional(v) -> {
        match fieldWriteArgTargetName(v) {
          case Some(fieldName) -> {
            val unsafeHere = match sigOpt { case Some(sig) -> callArgIsByrefMode(sig, ai, ""); case None -> true }
            if unsafeHere {
              markFieldNameUnsafeToLock(ctx.unsafeFieldNames, fieldName)
            }
          }
          case None -> {
          }
        }
      }
      case CANamed(nm, v, _) -> {
        match fieldWriteArgTargetName(v) {
          case Some(fieldName) -> {
            val unsafeHere = match sigOpt { case Some(sig) -> callArgIsByrefMode(sig, -1, nm); case None -> true }
            if unsafeHere {
              markFieldNameUnsafeToLock(ctx.unsafeFieldNames, fieldName)
            }
          }
          case None -> {
          }
        }
      }
    }
    ai = ai + 1
  }
}

// #6682: called at each `recordFields` merge collision (bare record name
// already registered by an earlier file/package in this build).  There is
// no cross-file symbol table to tell which of the two colliding
// declarations a given `k`-typed local actually resolves to — the same
// "no symbol table" limitation this whole pass's header comment already
// documents for nested field-access chains — so silently keeping the
// first-registered record's field-mutability map (the old behaviour) risks
// resolving a write through the SECOND record's differently-named field via
// the FIRST record's field map, finding nothing, and never marking it
// unsafe-to-lock.  Mark every field name from BOTH colliding declarations
// unsafe-to-lock outright instead: sound, if conservative, exactly like
// every other "can't resolve precisely" fallback in this pass (see
// `callArgIsByrefMode`'s doc comment for the same trade-off on the
// `funcSigs` side).
func markAllFieldsUnsafeToLock(unsafeSet: in Map[String, Bool], fields: in Map[String, Bool]): Unit {
  for fieldName in mapKeys(fields) {
    markFieldNameUnsafeToLock(unsafeSet, fieldName)
  }
}

// Accumulates into the caller-provided `into` map rather than returning a
// fresh one — the cross-package generic-return-type erasure gap this
// codebase's OWN "into: Map[...]" accumulator idiom exists to sidestep
// (`Lyric.ModeChecker` is a different package from every caller: `Msil.
// Bridge`, `Jvm.Bridge`, `Jvm.Codegen`), rather than returning `Map[String,
// Bool]` directly.
pub func computeFieldLockSafetyForBuild(files: in List[SourceFile], into: in Map[String, Bool]): Unit {
  val recordFields: Map[String, Map[String, Bool]] = newMap()
  val funcSigs: Map[String, FieldWriteFuncSig] = newMap()
  val ambiguousFuncNames: Map[String, Bool] = newMap()
  var fi = 0
  while fi < files.count {
    val fileFields = collectRecordFieldsOfFile(files[fi])
    for k in mapKeys(fileFields) {
      match mapGet(fileFields, k) {
        case Some(v) -> {
          if recordFields.containsKey(k) {
            match mapGet(recordFields, k) {
              case Some(existing) -> markAllFieldsUnsafeToLock(into, existing)
              case None -> {
              }
            }
            markAllFieldsUnsafeToLock(into, v)
          } else {
            recordFields.add(k, v)
          }
        }
        case None -> {
        }
      }
    }
    collectFuncSigsOfFile(files[fi], funcSigs, ambiguousFuncNames)
    fi = fi + 1
  }
  if mapIsEmpty(recordFields) {
    return
  }
  val discardedDiag: List[Diagnostic] = newList()
  var i = 0
  while i < files.count {
    walkFileForFieldWriteChecks(files[i], recordFields, discardedDiag, into, funcSigs)
    i = i + 1
  }
}

// ─────────────────────────────────────────────────────────────────────────────
// §10e. V0038 — write through an `in` parameter to a value record (#8289, D303).
//
// A record not declared `ref` is a value (D157, D222).  `in` makes a value
// read-only: the function may read it but not change it.  So these are V0038
// when the written field belongs to a `var`-field record of this file that is
// not `ref`, reached from an `in` parameter through value records only:
//   * assigning the field, plain or compound (`a.n = 7`, `a.inner.n += 1`,
//     `self.n = 7`, and the bare spelling `n = 7` of a field of `self: in T`);
//   * passing the field to an `out`/`inout` parameter (`addTo(a.n, 1)`,
//     `addTo(n, 1)`), because the callee assigns it in place (D183);
//   * calling a method whose receiver is `self: inout` on a value-record field
//     (`a.inner.reset()`).
// A `ref record` is a handle to a mutable object: `in` forbids rebinding the
// handle and the referent stays writable, so a path through a `ref record`
// field or binding is never checked.  Assigning the `in` binding itself is
// T0087, and passing it to `out`/`inout` or calling an `inout` method on it is
// T0085/T0166, in the type checker.  Collection element writes and writes
// through `val`/`let` bindings are not tracked (docs/01 §2.4, §5.2).
//
// Syntactic like V0015: it resolves only what one file declares, and skips a
// call or type it cannot resolve rather than guessing.  A binder that re-uses
// an `in` parameter's name (`val`, `let`, `var`, a pattern, a lambda
// parameter, a `for` variable, a `catch` binding) ends that parameter's scope.
// ─────────────────────────────────────────────────────────────────────────────
record InWriteCtx {
  diag: List[Diagnostic]
  // Names bound in the current scope, with the simple name of their type
  // ("" when unknown); `inNames` marks the ones that are `in` parameters.
  types: Map[String, String]
  inNames: Map[String, Bool]
  selfIn: Bool
  selfType: String
  fieldTypes: Map[String, Map[String, String]]
  // Records of this file that are not `ref`: record name -> field -> is `var`.
  valueRecords: Map[String, Map[String, Bool]]
  funcSigs: Map[String, FieldWriteFuncSig]
  methodSigs: Map[String, FieldWriteFuncSig]
}

record InWriteRoot {
  // Is the expression a place inside an `in` binding's value?
  rooted: Bool
  // Simple name of the expression's type, "" when unknown.
  ty: String
  // Field steps from the `in` binding (0 for the binding itself).
  steps: Int
  path: String
  base: String
}

record InWriteSnap {
  names: List[String]
  types: List[String]
  ins: List[Bool]
}

func inWriteSnapshot(ctx: in InWriteCtx): InWriteSnap {
  val ns: List[String] = newList()
  val ts: List[String] = newList()
  val bs: List[Bool] = newList()
  for k in mapKeys(ctx.types) {
    ns.add(k)
    match mapGet(ctx.types, k) {
      case Some(v) -> ts.add(v)
      case None -> ts.add("")
    }
    bs.add(ctx.inNames.containsKey(k))
  }
  InWriteSnap(names = ns, types = ts, ins = bs)
}

func inWriteClear(ctx: in InWriteCtx): Unit {
  val ks: List[String] = newList()
  for k in mapKeys(ctx.types) {
    ks.add(k)
  }
  var i = 0
  while i < ks.count {
    ctx.types.remove(ks[i])
    if ctx.inNames.containsKey(ks[i]) {
      ctx.inNames.remove(ks[i])
    }
    i = i + 1
  }
}

func inWriteRestore(ctx: in InWriteCtx, snap: in InWriteSnap): Unit {
  inWriteClear(ctx)
  var i = 0
  while i < snap.names.count {
    ctx.types.add(snap.names[i], snap.types[i])
    if snap.ins[i] {
      ctx.inNames.add(snap.names[i], true)
    }
    i = i + 1
  }
}

// Bind `name` as an ordinary (not `in`) local of type `ty`, ending the scope
// of any `in` parameter of the same name.
func inWriteBind(ctx: in InWriteCtx, name: in String, ty: in String): Unit {
  if ctx.types.containsKey(name) {
    ctx.types.remove(name)
  }
  if ctx.inNames.containsKey(name) {
    ctx.inNames.remove(name)
  }
  ctx.types.add(name, ty)
}

func inWritePathName(path: in ModulePath): String {
  if path.segments.count == 0 {
    return ""
  }
  var s = path.segments[0]
  var i = 1
  while i < path.segments.count {
    s = s + "." + path.segments[i]
    i = i + 1
  }
  s
}

func inWriteTypeName(t: in TypeExpr): String {
  match t.kind {
    case TRef(path) -> inWritePathName(path)
    case TParen(inner) -> inWriteTypeName(inner)
    case _ -> ""
  }
}

func inWriteCtorTypeName(e: in Expr): String {
  match e.kind {
    case ECall(fn, _) -> {
      match fn.kind {
        case EPath(path) -> inWritePathName(path)
        case _ -> ""
      }
    }
    case EParen(inner) -> inWriteCtorTypeName(inner)
    case _ -> ""
  }
}

func inWriteBindParam(ctx: in InWriteCtx, p: in Param): Unit {
  inWriteBind(ctx, p.name, inWriteTypeName(p.ty))
  match p.mode {
    case PMIn -> ctx.inNames.add(p.name, true)
    case _ -> {
    }
  }
}

func inWriteBindPattern(ctx: in InWriteCtx, pat: in Pattern): Unit {
  val names: List[String] = newList()
  fieldWriteCollectPatternNames(pat, names)
  var i = 0
  while i < names.count {
    inWriteBind(ctx, names[i], "")
    i = i + 1
  }
}

func inWriteLocalType(tyOpt: in Option[TypeExpr], initOpt: in Option[Expr]): String {
  var tn = ""
  match tyOpt {
    case Some(te) -> {
      tn = inWriteTypeName(te)
    }
    case None -> {
    }
  }
  if tn == "" {
    match initOpt {
      case Some(e) -> {
        tn = inWriteCtorTypeName(e)
      }
      case None -> {
      }
    }
  }
  tn
}

func inWriteFieldType(ctx: in InWriteCtx, recordName: in String, field: in String): String {
  if recordName == "" {
    return ""
  }
  match mapGet(ctx.fieldTypes, recordName) {
    case Some(fm) -> match mapGet(fm, field) { case Some(t) -> t; case None -> "" }
    case None -> ""
  }
}

// Is `field` a `var` field of the not-`ref` record `recordName` of this file?
func inWriteIsValueVarField(ctx: in InWriteCtx, recordName: in String, field: in String): Bool {
  match mapGet(ctx.valueRecords, recordName) {
    case Some(fm) -> match mapGet(fm, field) { case Some(isVar) -> isVar; case None -> false }
    case None -> false
  }
}

func inWriteHasField(ctx: in InWriteCtx, recordName: in String, field: in String): Bool {
  match mapGet(ctx.valueRecords, recordName) {
    case Some(fm) -> fm.containsKey(field)
    case None -> false
  }
}

func inWriteNoRoot(ty: in String): InWriteRoot {
  InWriteRoot(rooted = false, ty = ty, steps = 0, path = "", base = "")
}

// Is `e` an `in` binding, or a field path hanging off one through value
// records?  `ty` is the type of `e` itself whenever it can be told.
func inWriteRootOf(ctx: in InWriteCtx, e: in Expr): InWriteRoot {
  match e.kind {
    case EParen(inner) -> inWriteRootOf(ctx, inner)
    case ESelf -> if ctx.selfIn {
      InWriteRoot(rooted = true, ty = ctx.selfType, steps = 0, path = "self", base = "self")
    } else {
      inWriteNoRoot(ctx.selfType)
    }
    case EPath(path) -> {
      if path.segments.count != 1 {
        return inWriteNoRoot("")
      }
      val n = path.segments[0]
      match mapGet(ctx.types, n) {
        case Some(t) -> {
          if ctx.inNames.containsKey(n) {
            InWriteRoot(rooted = true, ty = t, steps = 0, path = n, base = n)
          } else {
            inWriteNoRoot(t)
          }
        }
        case None -> {
          // Not bound here: a bare field of the receiver.
          if ctx.selfIn and ctx.selfType != "" and ctx.valueRecords.containsKey(ctx.selfType) {
            if inWriteHasField(ctx, ctx.selfType, n) {
              InWriteRoot(rooted = true, ty = inWriteFieldType(ctx, ctx.selfType, n), steps = 1, path = "self." + n, base = "self")
            } else {
              inWriteNoRoot("")
            }
          } else {
            inWriteNoRoot("")
          }
        }
      }
    }
    case EMember(recv, f) -> {
      val r = inWriteRootOf(ctx, recv)
      val ft = inWriteFieldType(ctx, r.ty, f)
      if r.rooted and ctx.valueRecords.containsKey(r.ty) {
        InWriteRoot(rooted = true, ty = ft, steps = r.steps + 1, path = r.path + "." + f, base = r.base)
      } else {
        inWriteNoRoot(ft)
      }
    }
    case EIndex(recv, _) -> {
      val r = inWriteRootOf(ctx, recv)
      if r.rooted and ctx.valueRecords.containsKey(r.ty) {
        InWriteRoot(rooted = true, ty = "", steps = r.steps + 1, path = r.path + "[...]", base = r.base)
      } else {
        inWriteNoRoot("")
      }
    }
    case _ -> inWriteNoRoot("")
  }
}

func inWriteReport(ctx: in InWriteCtx, root: in InWriteRoot, what: in String, ownerType: in String, span: in Span): Unit {
  ctx.diag.add(
    errorDiagnostic(
      "V0038",
      what + ": '" + root.base + "' is an `in` parameter, which is read-only, and the record '" + ownerType +
        "' is a value (it is not declared `ref`); declare '" +
        root.base +
        "' `inout` if the function is meant to change the caller's value, or declare '" +
        ownerType +
        "' `ref record` if it is a mutable object that `in` may hand over",
      span
    )
  )
}

// The record type that owns the field `e` names, when `e` is a field of a
// not-`ref` record reached from an `in` binding and that field is `var`.
func inWriteOwnedVarField(ctx: in InWriteCtx, e: in Expr): InWriteRoot {
  match e.kind {
    case EParen(inner) -> inWriteOwnedVarField(ctx, inner)
    case EMember(recv, f) -> {
      val rr = inWriteRootOf(ctx, recv)
      if rr.rooted and inWriteIsValueVarField(ctx, rr.ty, f) {
        InWriteRoot(rooted = true, ty = rr.ty, steps = rr.steps + 1, path = rr.path + "." + f, base = rr.base)
      } else {
        inWriteNoRoot("")
      }
    }
    case EPath(path) -> {
      // A bare field of `self: in T`; the binding itself is T0087.
      val r = inWriteRootOf(ctx, e)
      if r.rooted and r.steps >= 1 and path.segments.count == 1 and inWriteIsValueVarField(ctx, ctx.selfType, path.segments[0]) {
        InWriteRoot(rooted = true, ty = ctx.selfType, steps = r.steps, path = r.path, base = r.base)
      } else {
        inWriteNoRoot("")
      }
    }
    case _ -> inWriteNoRoot("")
  }
}

func inWriteCheckTarget(ctx: in InWriteCtx, t: in Expr): Unit {
  val r = inWriteOwnedVarField(ctx, t)
  if r.rooted {
    inWriteReport(ctx, r, "cannot assign to '" + r.path + "'", r.ty, t.span)
  }
}

func inWriteSigOfFunc(fn: in FunctionDecl): FieldWriteFuncSig {
  val ms: List[ParamMode] = newList()
  val ns: List[String] = newList()
  var i = 0
  while i < fn.params.count {
    ms.add(fn.params[i].mode)
    ns.add(fn.params[i].name)
    i = i + 1
  }
  FieldWriteFuncSig(modes = ms, names = ns)
}

func inWriteIsByref(m: in ParamMode): Bool {
  match m {
    case PMOut -> true
    case PMInout -> true
    case PMIn -> false
  }
}

func inWriteArgExpr(a: in CallArg): Expr {
  match a {
    case CAPositional(v) -> v
    case CANamed(_, v, _) -> v
  }
}

// The parameter index `a` binds in `sig`: positional `ai` shifted past the
// receiver, or the named parameter; -1 when it cannot be told.
func inWriteParamIndex(sig: in FieldWriteFuncSig, a: in CallArg, ai: in Int, offset: in Int): Int {
  match a {
    case CAPositional(_) -> {
      val idx = ai + offset
      if idx < sig.modes.count {
        idx
      } else {
        -1
      }
    }
    case CANamed(nm, _, _) -> {
      var found = -1
      var pi = 0
      while pi < sig.names.count {
        if sig.names[pi] == nm {
          found = pi
        }
        pi = pi + 1
      }
      found
    }
  }
}

func inWriteCheckCall(ctx: in InWriteCtx, fn: in Expr, args: in List[CallArg]): Unit {
  var sigOpt: Option[FieldWriteFuncSig] = None
  // Index of the first parameter `args[0]` binds.
  var offset = 0
  // The receiver expression, when the call passes one by method syntax.
  var recv: Option[Expr] = None
  match fn.kind {
    case EPath(p) -> {
      if p.segments.count == 1 {
        val name = p.segments[0]
        var sibling = false
        if ctx.selfType != "" and not ctx.types.containsKey(name) {
          match mapGet(ctx.methodSigs, ctx.selfType + "." + name) {
            case Some(s) -> {
              // A bare call of a sibling method dispatches on `self`.
              sigOpt = Some(value = s)
              sibling = true
              if s.names.count > 0 and s.names[0] == "self" {
                offset = 1
              }
            }
            case None -> {
            }
          }
        }
        if not sibling {
          sigOpt = mapGet(ctx.funcSigs, name)
        }
      } else if p.segments.count >= 2 {
        val key = inWritePathName(p)
        sigOpt = mapGet(ctx.methodSigs, key)
        if isNone(sigOpt) {
          sigOpt = mapGet(ctx.funcSigs, key)
        }
      }
    }
    case EMember(r, m) -> {
      val rr = inWriteRootOf(ctx, r)
      if rr.ty != "" {
        var foundMethod: Option[FieldWriteFuncSig] = mapGet(ctx.methodSigs, rr.ty + "." + m)
        if isNone(foundMethod) {
          foundMethod = mapGet(ctx.funcSigs, rr.ty + "." + m)
        }
        match foundMethod {
          case Some(s) -> {
            if s.names.count > 0 and s.names[0] == "self" {
              sigOpt = Some(value = s)
              offset = 1
              recv = Some(value = r)
            }
          }
          case None -> {
          }
        }
      }
    }
    case _ -> {
    }
  }
  match sigOpt {
    case None -> {
    }
    case Some(sig) -> {
      match recv {
        case Some(r) -> {
          if sig.modes.count > 0 and inWriteIsByref(sig.modes[0]) {
            // `a.inner.reset()` changes `a.inner` when `inner` is a value
            // record reached from the `in` binding.
            val rr = inWriteRootOf(ctx, r)
            if rr.rooted and rr.steps >= 1 and ctx.valueRecords.containsKey(rr.ty) {
              inWriteReport(ctx, rr, "cannot call a method that takes `self: inout` on '" + rr.path + "'", rr.ty, r.span)
            }
          }
        }
        case None -> {
        }
      }
      var ai = 0
      while ai < args.count {
        val idx = inWriteParamIndex(sig, args[ai], ai, offset)
        if idx >= 0 and inWriteIsByref(sig.modes[idx]) {
          val x = inWriteArgExpr(args[ai])
          val xr = inWriteOwnedVarField(ctx, x)
          if xr.rooted {
            inWriteReport(
              ctx,
              xr,
              "cannot pass '" + xr.path + "' to the `out`/`inout` parameter '" + sig.names[idx] + "'",
              xr.ty,
              x.span
            )
          }
        }
        ai = ai + 1
      }
    }
  }
}

func inWriteWalkExpr(ctx: in InWriteCtx, e: in Expr): Unit {
  match e.kind {
    case EAssign(t, _, v) -> {
      inWriteCheckTarget(ctx, t)
      inWriteWalkExpr(ctx, t)
      inWriteWalkExpr(ctx, v)
    }
    case EAwait(inner) -> inWriteWalkExpr(ctx, inner)
    case EYield(inner) -> inWriteWalkExpr(ctx, inner)
    case ESpawn(inner) -> inWriteWalkExpr(ctx, inner)
    case ETry(inner) -> inWriteWalkExpr(ctx, inner)
    case EOld(inner) -> inWriteWalkExpr(ctx, inner)
    case EPropagate(inner) -> inWriteWalkExpr(ctx, inner)
    case EParen(inner) -> inWriteWalkExpr(ctx, inner)
    case ETuple(exprs) -> {
      var i = 0
      while i < exprs.count {
        inWriteWalkExpr(ctx, exprs[i])
        i = i + 1
      }
    }
    case EList(exprs) -> {
      var i = 0
      while i < exprs.count {
        inWriteWalkExpr(ctx, exprs[i])
        i = i + 1
      }
    }
    case EIf(cond, thenB, elseOpt, _) -> {
      inWriteWalkExpr(ctx, cond)
      inWriteWalkEob(ctx, thenB)
      match elseOpt {
        case Some(eb) -> inWriteWalkEob(ctx, eb)
        case None -> {
        }
      }
    }
    case EMatch(scrutinee, arms) -> {
      inWriteWalkExpr(ctx, scrutinee)
      var ai = 0
      while ai < arms.count {
        val snap = inWriteSnapshot(ctx)
        inWriteBindPattern(ctx, arms[ai].pattern)
        match arms[ai].guard {
          case Some(g) -> inWriteWalkExpr(ctx, g)
          case None -> {
          }
        }
        inWriteWalkEob(ctx, arms[ai].body)
        inWriteRestore(ctx, snap)
        ai = ai + 1
      }
    }
    case EForall(_, _, _, _) -> {
    }
    case EExists(_, _, _, _) -> {
    }
    case ETypeApp(fn, _) -> inWriteWalkExpr(ctx, fn)
    case EIndex(recv, indices) -> {
      inWriteWalkExpr(ctx, recv)
      var i = 0
      while i < indices.count {
        inWriteWalkExpr(ctx, indices[i])
        i = i + 1
      }
    }
    case EMember(recv, _) -> inWriteWalkExpr(ctx, recv)
    case EPrefix(_, x) -> inWriteWalkExpr(ctx, x)
    case EBinop(_, l, r) -> {
      inWriteWalkExpr(ctx, l)
      inWriteWalkExpr(ctx, r)
    }
    case ECall(fn, args) -> {
      inWriteCheckCall(ctx, fn, args)
      inWriteWalkExpr(ctx, fn)
      var ai = 0
      while ai < args.count {
        inWriteWalkExpr(ctx, inWriteArgExpr(args[ai]))
        ai = ai + 1
      }
    }
    case EBlock(blk) -> inWriteWalkBlock(ctx, blk, newList())
    case EUnsafe(blk) -> inWriteWalkBlock(ctx, blk, newList())
    case ELambda(lambdaParams, body) -> {
      val names: List[String] = newList()
      var li = 0
      while li < lambdaParams.count {
        names.add(lambdaParams[li].name)
        li = li + 1
      }
      inWriteWalkBlock(ctx, body, names)
    }
    case EInterpolated(segs) -> {
      var si = 0
      while si < segs.count {
        match segs[si] {
          case ISExpr(x) -> inWriteWalkExpr(ctx, x)
          case ISText(_, _) -> {
          }
        }
        si = si + 1
      }
    }
    case ERange(bound) -> {
      match bound {
        case RBClosed(lo, hi) -> {
          inWriteWalkExpr(ctx, lo)
          inWriteWalkExpr(ctx, hi)
        }
        case RBHalfOpen(lo, hi, _) -> {
          inWriteWalkExpr(ctx, lo)
          inWriteWalkExpr(ctx, hi)
        }
        case RBLowerOpen(hi) -> inWriteWalkExpr(ctx, hi)
        case RBUpperOpen(lo) -> inWriteWalkExpr(ctx, lo)
      }
    }
    case ELiteral(_) -> {
    }
    case EPath(_) -> {
    }
    case ESelf -> {
    }
    case EResult -> {
    }
    case EError -> {
    }
  }
}

func inWriteWalkEob(ctx: in InWriteCtx, eob: in ExprOrBlock): Unit {
  match eob {
    case EOBExpr(e) -> inWriteWalkExpr(ctx, e)
    case EOBBlock(blk) -> inWriteWalkBlock(ctx, blk, newList())
  }
}

func inWriteWalkStmt(ctx: in InWriteCtx, st: in Statement): Unit {
  match st.kind {
    case SLocal(binding) -> {
      match binding {
        case LBVal(pat, tyOpt, init) -> {
          inWriteWalkExpr(ctx, init)
          val initRoot = inWriteRootOf(ctx, init)
          inWriteBindPattern(ctx, pat)
          match pat.kind {
            case PBinding(nm, _) -> {
              val locTy = inWriteLocalType(tyOpt, Some(value = init))
              val effTy = if locTy != "" { locTy } else { initRoot.ty }
              inWriteBind(ctx, nm, effTy)
              if initRoot.rooted and effTy != "" and ctx.valueRecords.containsKey(effTy) {
                ctx.inNames.add(nm, true)
              }
            }
            case _ -> {
            }
          }
        }
        case LBLet(name, tyOpt, init) -> {
          inWriteWalkExpr(ctx, init)
          val initRoot = inWriteRootOf(ctx, init)
          val locTy = inWriteLocalType(tyOpt, Some(value = init))
          val effTy = if locTy != "" { locTy } else { initRoot.ty }
          inWriteBind(ctx, name, effTy)
          if initRoot.rooted and effTy != "" and ctx.valueRecords.containsKey(effTy) {
            ctx.inNames.add(name, true)
          }
        }
        case LBVar(name, tyOpt, initOpt) -> {
          match initOpt {
            case Some(init) -> inWriteWalkExpr(ctx, init)
            case None -> {
            }
          }
          inWriteBind(ctx, name, inWriteLocalType(tyOpt, initOpt))
        }
      }
    }
    case SAssign(t, _, v) -> {
      inWriteCheckTarget(ctx, t)
      inWriteWalkExpr(ctx, t)
      inWriteWalkExpr(ctx, v)
    }
    case SReturn(valOpt) -> {
      match valOpt {
        case Some(v) -> inWriteWalkExpr(ctx, v)
        case None -> {
        }
      }
    }
    case SThrow(x) -> inWriteWalkExpr(ctx, x)
    case STry(body, catches, finally_) -> {
      inWriteWalkBlock(ctx, body, newList())
      var ci = 0
      while ci < catches.count {
        val names: List[String] = newList()
        match catches[ci].bindName {
          case Some(nm) -> names.add(nm)
          case None -> {
          }
        }
        inWriteWalkBlock(ctx, catches[ci].body, names)
        ci = ci + 1
      }
      match finally_ {
        case Some(fb) -> inWriteWalkBlock(ctx, fb, newList())
        case None -> {
        }
      }
    }
    case SDefer(body) -> inWriteWalkBlock(ctx, body, newList())
    case SScope(_, body) -> inWriteWalkBlock(ctx, body, newList())
    case SFor(_, pat, iter, body) -> {
      inWriteWalkExpr(ctx, iter)
      val names: List[String] = newList()
      fieldWriteCollectPatternNames(pat, names)
      inWriteWalkBlock(ctx, body, names)
    }
    case SWhile(_, cond, body) -> {
      inWriteWalkExpr(ctx, cond)
      inWriteWalkBlock(ctx, body, newList())
    }
    case SLoop(_, body) -> inWriteWalkBlock(ctx, body, newList())
    case SExpr(x) -> inWriteWalkExpr(ctx, x)
    case SInvariant(_) -> {
    }
    case SRule(_, _) -> {
    }
    case SBreak(_) -> {
    }
    case SContinue(_) -> {
    }
    case SItem(_) -> {
    }
  }
}

func inWriteWalkBlock(ctx: in InWriteCtx, blk: in Block, binders: in List[String]): Unit {
  val snap = inWriteSnapshot(ctx)
  var bi = 0
  while bi < binders.count {
    inWriteBind(ctx, binders[bi], "")
    bi = bi + 1
  }
  var i = 0
  while i < blk.statements.count {
    inWriteWalkStmt(ctx, blk.statements[i])
    i = i + 1
  }
  inWriteRestore(ctx, snap)
}

func inWriteCheckFunc(
  diag: in List[Diagnostic],
  fieldTypes: in Map[String, Map[String, String]],
  valueRecords: in Map[String, Map[String, Bool]],
  funcSigs: in Map[String, FieldWriteFuncSig],
  methodSigs: in Map[String, FieldWriteFuncSig],
  fn: in FunctionDecl,
  selfType: in String,
): Unit {
  match fn.body {
    case None -> {
    }
    case Some(body) -> {
      var selfIn = false
      var pi = 0
      while pi < fn.params.count {
        if fn.params[pi].name == "self" {
          match fn.params[pi].mode {
            case PMIn -> {
              selfIn = true
            }
            case _ -> {
            }
          }
        }
        pi = pi + 1
      }
      val types: Map[String, String] = newMap()
      val inNames: Map[String, Bool] = newMap()
      val ctx = InWriteCtx(
        diag = diag,
        types = types,
        inNames = inNames,
        selfIn = selfIn,
        selfType = selfType,
        fieldTypes = fieldTypes,
        valueRecords = valueRecords,
        funcSigs = funcSigs,
        methodSigs = methodSigs
      )
      var i = 0
      while i < fn.params.count {
        if fn.params[i].name != "self" {
          inWriteBindParam(ctx, fn.params[i])
        }
        i = i + 1
      }
      match body {
        case FBExpr(e) -> inWriteWalkExpr(ctx, e)
        case FBBlock(blk) -> inWriteWalkBlock(ctx, blk, newList())
      }
    }
  }
}

func inWriteFieldTypesOf(members: in List[RecordMember]): Map[String, String] {
  val m: Map[String, String] = newMap()
  var i = 0
  while i < members.count {
    match members[i] {
      case RMField(field) -> {
        if not m.containsKey(field.name) {
          m.add(field.name, inWriteTypeName(field.ty))
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  m
}

func inWriteFieldMutabilityOf(members: in List[RecordMember]): Map[String, Bool] {
  val m: Map[String, Bool] = newMap()
  var i = 0
  while i < members.count {
    match members[i] {
      case RMField(field) -> {
        if not m.containsKey(field.name) {
          m.add(field.name, field.isMutable)
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
  m
}

// A method registered twice under one `Type.name` key is dropped, so a call
// is never checked against the wrong declaration.
func inWriteRegisterMethod(
  sigs: in Map[String, FieldWriteFuncSig],
  ambiguous: in Map[String, Bool],
  key: in String,
  fn: in FunctionDecl,
): Unit {
  if ambiguous.containsKey(key) {
    return
  }
  if sigs.containsKey(key) {
    sigs.remove(key)
    ambiguous.add(key, true)
  } else {
    sigs.add(key, inWriteSigOfFunc(fn))
  }
}

func inWriteMarkNotValue(marks: in Map[String, Bool], name: in String): Unit {
  if not marks.containsKey(name) {
    marks.add(name, true)
  }
}

func inWriteSeedItems(
  items: in List[Item],
  skipNames: in Map[String, Bool],
  fieldTypes: in Map[String, Map[String, String]],
  valueRecords: in Map[String, Map[String, Bool]],
  refOrAmbiguous: in Map[String, Bool],
  methodSigs: in Map[String, FieldWriteFuncSig],
  ambiguousMethods: in Map[String, Bool],
): Unit {
  var i = 0
  while i < items.count {
    match items[i].kind {
      case IRecord(decl) -> {
        if not skipNames.containsKey(decl.name) {
          if fieldTypes.containsKey(decl.name) {
            inWriteMarkNotValue(refOrAmbiguous, decl.name)
          } else {
            fieldTypes.add(decl.name, inWriteFieldTypesOf(decl.members))
            if decl.isRef {
              inWriteMarkNotValue(refOrAmbiguous, decl.name)
            } else {
              valueRecords.add(decl.name, inWriteFieldMutabilityOf(decl.members))
            }
          }
          var mi = 0
          while mi < decl.members.count {
            match decl.members[mi] {
              case RMFunc(fn) -> inWriteRegisterMethod(methodSigs, ambiguousMethods, decl.name + "." + fn.name, fn)
              case _ -> {
              }
            }
            mi = mi + 1
          }
        }
      }
      case IExposedRec(decl) -> {
        if not skipNames.containsKey(decl.name) {
          inWriteMarkNotValue(refOrAmbiguous, decl.name)
          if not fieldTypes.containsKey(decl.name) {
            fieldTypes.add(decl.name, inWriteFieldTypesOf(decl.members))
          }
        }
      }
      case IImpl(decl) -> {
        val tn = inWriteTypeName(decl.target)
        if tn != "" and not skipNames.containsKey(tn) {
          var mi = 0
          while mi < decl.members.count {
            match decl.members[mi] {
              case IMplFunc(fn) -> inWriteRegisterMethod(methodSigs, ambiguousMethods, tn + "." + fn.name, fn)
              case _ -> {
              }
            }
            mi = mi + 1
          }
        }
      }
      case _ -> {
      }
    }
    i = i + 1
  }
}

func checkWritesThroughInParamsWithExtra(
  file: in SourceFile, extraItems: in List[Item], diag: in List[Diagnostic]
): Unit {
  val fieldTypes: Map[String, Map[String, String]] = newMap()
  val valueRecords: Map[String, Map[String, Bool]] = newMap()
  // A name declared twice in a file (`ref` in one place, not in another) is
  // dropped from `valueRecords`, so it is never judged by the wrong one.
  val refOrAmbiguous: Map[String, Bool] = newMap()
  val funcSigs: Map[String, FieldWriteFuncSig] = newMap()
  val ambiguousFuncs: Map[String, Bool] = newMap()
  val methodSigs: Map[String, FieldWriteFuncSig] = newMap()
  val ambiguousMethods: Map[String, Bool] = newMap()
  collectFuncSigsOfFile(file, funcSigs, ambiguousFuncs)
  val localFuncNames: Map[String, Bool] = newMap()
  val localTypeNames: Map[String, Bool] = newMap()
  for it in file.items {
    match it.kind {
      case IFunc(fn) -> if not localFuncNames.containsKey(fn.name) { localFuncNames.add(fn.name, true) }
      case IRecord(decl) -> if not localTypeNames.containsKey(decl.name) { localTypeNames.add(decl.name, true) }
      case IExposedRec(decl) -> if not localTypeNames.containsKey(decl.name) { localTypeNames.add(decl.name, true) }
      case _ -> ()
    }
  }
  val noSkip: Map[String, Bool] = newMap()
  inWriteSeedItems(file.items, noSkip, fieldTypes, valueRecords, refOrAmbiguous, methodSigs, ambiguousMethods)
  if extraItems.count > 0 {
    var ei = 0
    while ei < extraItems.count {
      match extraItems[ei].kind {
        case IFunc(fn) -> {
          if not localFuncNames.containsKey(fn.name) {
            if ambiguousFuncs.containsKey(fn.name) {
            } else if funcSigs.containsKey(fn.name) {
              funcSigs.remove(fn.name)
              ambiguousFuncs.add(fn.name, true)
            } else {
              funcSigs.add(fn.name, inWriteSigOfFunc(fn))
            }
          }
        }
        case _ -> ()
      }
      ei = ei + 1
    }
    inWriteSeedItems(extraItems, localTypeNames, fieldTypes, valueRecords, refOrAmbiguous, methodSigs, ambiguousMethods)
  }
  for k in mapKeys(refOrAmbiguous) {
    if valueRecords.containsKey(k) {
      valueRecords.remove(k)
    }
  }
  if mapIsEmpty(valueRecords) {
    return
  }
  var j = 0
  while j < file.items.count {
    match file.items[j].kind {
      case IFunc(fn) -> inWriteCheckFunc(diag, fieldTypes, valueRecords, funcSigs, methodSigs, fn, "")
      case IRecord(decl) | IExposedRec(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case RMFunc(fn) -> inWriteCheckFunc(diag, fieldTypes, valueRecords, funcSigs, methodSigs, fn, decl.name)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case IImpl(decl) -> {
        val tn = fieldWriteSimpleTypeName(decl.target)
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMplFunc(fn) -> inWriteCheckFunc(diag, fieldTypes, valueRecords, funcSigs, methodSigs, fn, tn)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case IProtected(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case PMFunc(fn) -> inWriteCheckFunc(diag, fieldTypes, valueRecords, funcSigs, methodSigs, fn, decl.name)
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case IInterface(decl) -> {
        var mi = 0
        while mi < decl.members.count {
          match decl.members[mi] {
            case IMFunc(fn) -> inWriteCheckFunc(diag, fieldTypes, valueRecords, funcSigs, methodSigs, fn, "")
            case _ -> {
            }
          }
          mi = mi + 1
        }
      }
      case _ -> {
      }
    }
    j = j + 1
  }
}

func checkWritesThroughInParams(file: in SourceFile, diag: in List[Diagnostic]): Unit {
  val noExtra: List[Item] = newList()
  checkWritesThroughInParamsWithExtra(file, noExtra, diag)
}

// ─────────────────────────────────────────────────────────────────────────────
// §11. Public entry points.
// ─────────────────────────────────────────────────────────────────────────────
pub func checkFileWithImportsAndExtra(
  file: in SourceFile,
  imports: in List[ImportedMeta],
  extraItems: in List[Item],
  implicit: in ImplicitAwaits = noImplicitAwaits(),
): ModeCheckResult {
  val diag: List[Diagnostic] = newList()
  val fileLevel = levelOfFile(file, diag)
  checkAwaitInTry(file, fileLevel, implicit, diag)
  checkSpawnConsumption(file, fileLevel, diag)
  checkNativeFfiBoundary(file, diag)
  checkImmutableFieldWrites(file, diag)
  checkWritesThroughInParamsWithExtra(file, extraItems, diag)
  if not vlIsProofRequired(fileLevel) {
    return ModeCheckResult(level = fileLevel, diagnostics = diag)
  }
  val callees = calleeTableOfFile(fileLevel, file)
  val views = importViews(file, imports)
  val axiomCalls: List[AxiomCall] = newList()
  val unsafeBlocks: List[UnsafeUse] = newList()
  var i = 0
  while i < file.items.count {
    match file.items[i].kind {
      case IFunc(fn) -> checkFunctionCalls(fileLevel, callees, views, diag, axiomCalls, fn)
      case _ -> {
      }
    }
    i = i + 1
  }
  checkAxiomBodies(fileLevel, file, diag)
  checkQuantifierDomains(fileLevel, file, diag)
  checkUnsafeSites(fileLevel, file, unsafeBlocks)
  checkImportLevels(fileLevel, file, imports, diag)
  ModeCheckResult(level = fileLevel, diagnostics = diag, axiomCalls = axiomCalls, unsafeBlocks = unsafeBlocks)
}

pub func checkFileWithImports(file: in SourceFile, imports: in List[ImportedMeta]): ModeCheckResult {
  val noExtra: List[Item] = newList()
  checkFileWithImportsAndExtra(file, imports, noExtra)
}

pub func checkFileWithExtraItems(file: in SourceFile, extraItems: in List[Item]): ModeCheckResult {
  val imports: List[ImportedMeta] = newList()
  checkFileWithImportsAndExtra(file, imports, extraItems)
}

pub func checkFile(file: in SourceFile): ModeCheckResult {
  val imports: List[ImportedMeta] = newList()
  checkFileWithImports(file, imports)
}
