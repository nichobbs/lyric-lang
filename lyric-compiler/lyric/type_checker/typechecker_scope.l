//! typechecker_scope.l — lexical scope and generic-context stacks.
//! Mirrors compiler/src/Lyric.TypeChecker/Scope.fs.
package Lyric.TypeChecker

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser

// ─────────────────────────────────────────────────────────────────────────────
// §1. Local binding — a single val/var/let or parameter in scope.
// ─────────────────────────────────────────────────────────────────────────────
@stable(since = "0.1")
pub record ScopeBinding {
  name: String
  ty: Type
  isMutable: Bool
  /// The `SymbolTable.openBindingSites` key of an open binding (#7788), ""
  /// for every other binding.
  openSite: String = ""
  /// An `out`/`inout` parameter, which refers to the caller's place (D183).
  byRefParam: Bool = false
  /// The value a lambda captures of an enclosing function's `out`/`inout`
  /// parameter (D183): the lambda holds the value, never the caller's place,
  /// so the binding is immutable inside it (`inferLambda`).
  capturedByRefParam: Bool = false
  // ─────────────────────────────────────────────────────────────────────────────
  // §2. Scope — stack of lexical frames (flat list + watermark indices).
  // ─────────────────────────────────────────────────────────────────────────────
  // `returnTy` / `genericNames` carry the enclosing function's declared return
  // type and type-parameter names so that value-position blocks and branch
  // expressions (`EBlock`/`EUnsafe`/`EIf`/`EMatch`/`EResult`) can be typed inside
  // `inferExpr` without re-threading them through every call site (D081).  They
  // are Scope-level (set once at function entry, untouched by frame push/pop), so
  // a nested block sees the same enclosing context.
}

@stable(since = "0.1")
pub record Scope {
  bindings: List[ScopeBinding]
  frameStarts: List[Int]
  returnTy: Type
  genericNames: List[String]
  /// The declaration that binds each of `genericNames`, parallel to it; empty
  /// when no binder is known (a type annotation then resolves to a parameter
  /// of unknown owner, which matches any binder).
  genericOwners: List[String]
  // #6467: the ORIGINAL (pre-erasure) return-type annotation `TypeExpr` that
  // `returnTy` was resolved from, when one exists — carries `aliasName` when
  // the user wrote an alias here (mirrors `fn.ret`, D-progress-765).
  // `renderTypeExpr` pairs it with `returnTy` to render `Meters (aka Long)`
  // instead of the bare underlying name.  `None` outside a function body, or
  // for a synthetic `TyError`/lambda-body context that has no source annotation.
  returnTyExpr: Option[TypeExpr]
  // A scope with no enclosing-function context — `returnTy` defaults to `TyError`
  // (the universal unifier, so a stray `EResult`/block read stays lenient) and no
  // generic names.  Used by callers that type expressions outside a function body.
  // #6485: the enclosing member's own field names, resolved to their declared
  // `Type`s — lets `self.field` (the `ESelf` receiver spelling) resolve the
  // same way the bare-name spelling already does via `checkFunctionBody`'s
  // `extraLocals` (protected members only; record/impl methods have no
  // bare-name spelling — `self.field` is their only spelling, #6487). Empty
  // for every non-member scope.
  selfFields: Map[String, Type]
  // #6487: true exactly when this scope belongs to a checked MEMBER body
  // (protected entry/func, record-body method, impl method) — independent of
  // `selfFields.count`, so a zero-field member's `self.x` still resolves
  // through the "is this a checked member context" branch and reports a
  // genuine T0020 instead of silently falling through to the lenient `TySelf`
  // handling that non-member `self`-bearing contexts (interface default
  // methods, a `Self`-typed ordinary parameter) still get. `false` for every
  // scope outside these three member-body callers.
  selfChecked: Bool
  // #6487 review: the enclosing member's own nominal type — `TyError` unless
  // this scope belongs to a record-body or impl method whose self type is a
  // real record (never seeded for protected members, matching the #6483
  // bare-sibling-dispatch gap those deliberately still carry). Lets a BARE
  // sibling-method call with no receiver at all (`dup()` inside another
  // method of the same record/impl, #1722/#6435 — codegen's `ctx.selfClass`
  // general-static-call fallback on both backends) resolve against this
  // type's method-signature space instead of raising a false T0020, exactly
  // as an explicit `self.dup()` call already would.
  selfType: Type
  // Non-empty while a contract clause or loop invariant is being checked
  // (#7228): a call made there must resolve to a `@pure` function (T0133).
  contractDepth: List[Int]
  // Set for a lambda body, where `?` is F0020.
  isLambdaBody: Bool = false
  // The enclosing function's resolved `where` bounds, so an operator on a
  // type parameter can be checked against the markers it promises (#7996,
  // #8017).  Empty outside a function body.
  bounds: List[ResolvedBound]
}

pub func newScope(): Scope {
  val bindings: List[ScopeBinding] = newList()
  val starts: List[Int] = newList()
  starts.add(0)
  val noReturnTyExpr: Option[TypeExpr] = None
  val noSelfFields: Map[String, Type] = newMap()
  Scope(
    bindings = bindings,
    frameStarts = starts,
    returnTy = tyErrorSilent(),
    genericNames = newList(),
    genericOwners = newList(),
    returnTyExpr = noReturnTyExpr,
    selfFields = noSelfFields,
    selfChecked = false,
    selfType = tyErrorSilent(),
    contractDepth = newList(),
    bounds = newList()
  )
}

// A scope seeded with the enclosing function's return type and generic-parameter
// names, used by `checkFunctionBody` so value-position blocks/branches inside
// the body type against the real return context.  `returnTyExpr` is the
// original declared-return-type `TypeExpr` (`fn.ret`) when the caller has one,
// so alias-aware diagnostics (T0064/T0065 and friends) can render the alias
// name the user wrote instead of the bare resolved type (#6467).  `selfFields`
// is the enclosing member's field-name-to-type map (#6485/#6487, empty for
// every non-member caller); `selfChecked` (#6487) is set independently of
// `selfFields.count` so a zero-field member still gets strict `self.<name>`
// resolution.
pub func newScopeForFunction(
  returnTy: in Type,
  genericNames: in List[String],
  returnTyExpr: in Option[TypeExpr],
  selfFields: in Map[String, Type],
  selfChecked: in Bool,
  selfType: in Type,
): Scope {
  val noBounds: List[ResolvedBound] = newList()
  newScopeForBoundedFunction(returnTy, genericNames, noBounds, returnTyExpr, selfFields, selfChecked, selfType)
}

// `newScopeForFunction` for a function body whose generic parameters carry
// `where` bounds: an operator on a parameter is accepted when a bound promises
// it.
pub func newScopeForBoundedFunction(
  returnTy: in Type,
  genericNames: in List[String],
  bounds: in List[ResolvedBound],
  returnTyExpr: in Option[TypeExpr],
  selfFields: in Map[String, Type],
  selfChecked: in Bool,
  selfType: in Type,
): Scope {
  val bindings: List[ScopeBinding] = newList()
  val starts: List[Int] = newList()
  starts.add(0)
  Scope(
    bindings = bindings,
    frameStarts = starts,
    returnTy = returnTy,
    genericNames = genericNames,
    genericOwners = newList(),
    returnTyExpr = returnTyExpr,
    selfFields = selfFields,
    selfChecked = selfChecked,
    selfType = selfType,
    contractDepth = newList(),
    bounds = bounds
  )
}

/// Record the binder of each of the scope's generic parameters.
pub func scopeSetGenericOwners(sc: in Scope, owners: in List[String]): Unit {
  for o in owners {
    sc.genericOwners.add(o)
  }
}

/// Push the scope's generic parameters, with their binders, into `ctx`.
pub func gctxPushScope(ctx: in GenericContext, sc: in Scope): Unit {
  gctxPushEach(ctx, sc.genericNames, sc.genericOwners)
}

pub func scopePush(sc: in Scope): Unit {
  sc.frameStarts.add(sc.bindings.count)
}

pub func scopePop(sc: in Scope): Unit {
  val n = sc.frameStarts.count
  if n > 1 {
    val start = sc.frameStarts[n - 1]
    val toRemove = sc.bindings.count - start
    var j = 0
    while j < toRemove {
      sc.bindings.removeAt(sc.bindings.count - 1)
      j = j + 1
    }
    sc.frameStarts.removeAt(n - 1)
  }
}

pub func scopeAdd(sc: in Scope, b: in ScopeBinding): Unit {
  sc.bindings.add(b)
}

pub func scopeTryFind(sc: in Scope, name: in String): Option[ScopeBinding] {
  var i = sc.bindings.count - 1
  while i >= 0 {
    if sc.bindings[i].name == name {
      return Some(value = sc.bindings[i])
    }
    i = i - 1
  }
  None
}

// ─────────────────────────────────────────────────────────────────────────────
// §3. GenericContext — type-parameter names currently in scope.
// ─────────────────────────────────────────────────────────────────────────────
@stable(since = "0.1")
pub record GenericContext {
  params: List[String]
  /// The declaration that binds each parameter, parallel to `params` (the
  /// qualified name of a function, method or type; empty where no binder is
  /// known).  Two nested declarations that each bind a `T` get distinct
  /// `TyParam`s (docs/70 §5.1).
  owners: List[String]
  stackDepths: List[Int]
}

pub func newGenericContext(): GenericContext {
  val params: List[String] = newList()
  val depths: List[Int] = newList()
  val owners: List[String] = newList()
  GenericContext(params = params, owners = owners, stackDepths = depths)
}

/// I0001: a type parameter reached the checker without the declaration that
/// binds it.  Every parameter has a binder (docs/70 §5.1), so this is a
/// compiler bug at the site that pushed the names, never a user error.
func ownerlessParamsBug(names: in List[String]): Unit {
  panic(
    "I0001: internal compiler error: type parameter(s) " + genericNameList(names) +
      " pushed into a generic context with no binding declaration"
  )
}

func genericNameList(names: in List[String]): String {
  var s = ""
  var i = 0
  while i < names.count {
    s = if i == 0 { names[i] } else { s + ", " + names[i] }
    i = i + 1
  }
  s
}

/// Push `names` as the type parameters bound by the declaration `owner`.  An
/// empty `owner` is an internal error (I0001).
pub func gctxPushOwned(ctx: in GenericContext, names: in List[String], owner: in String): Unit {
  if names.count > 0 and owner.length == 0 {
    ownerlessParamsBug(names)
  }
  ctx.stackDepths.add(ctx.params.count)
  var i = 0
  while i < names.count {
    ctx.params.add(names[i])
    ctx.owners.add(owner)
    i = i + 1
  }
}

/// Push `names` with one owner per name (a scope's parameters, which come
/// from an owner type and the member itself).  The lists must be parallel and
/// every owner non-empty, else I0001.
pub func gctxPushEach(ctx: in GenericContext, names: in List[String], owners: in List[String]): Unit {
  if owners.count != names.count {
    panic(
      "I0001: internal compiler error: generic context pushed " + toString(names.count) + " type parameter name(s) (" +
        genericNameList(names) +
        ") with " +
        toString(owners.count) +
        " binder(s)"
    )
  }
  ctx.stackDepths.add(ctx.params.count)
  var i = 0
  while i < names.count {
    if owners[i].length == 0 {
      ownerlessParamsBug(names)
    }
    ctx.params.add(names[i])
    ctx.owners.add(owners[i])
    i = i + 1
  }
}

/// The binder of the innermost parameter named `name` (empty if none).
pub func gctxOwnerOf(ctx: in GenericContext, name: in String): String {
  var i = ctx.params.count - 1
  while i >= 0 {
    if ctx.params[i] == name {
      return ctx.owners[i]
    }
    i = i - 1
  }
  ""
}

pub func gctxPop(ctx: in GenericContext): Unit {
  val n = ctx.stackDepths.count
  if n > 0 {
    val start = ctx.stackDepths[n - 1]
    val toRemove = ctx.params.count - start
    var j = 0
    while j < toRemove {
      ctx.params.removeAt(ctx.params.count - 1)
      ctx.owners.removeAt(ctx.owners.count - 1)
      j = j + 1
    }
    ctx.stackDepths.removeAt(n - 1)
  }
}

pub func gctxIsTypeParam(ctx: in GenericContext, name: in String): Bool {
  var i = 0
  while i < ctx.params.count {
    if ctx.params[i] == name {
      return true
    }
    i = i + 1
  }
  false
}
