//! erase.l - Lyric.Tir.Erase: the JVM erasure pass (docs/70 §7.3, D930).
//!
//! The JVM compiles a generic record, union or interface to one class whose slots that are declared as a bare type
//! parameter are `Object`s (`value: T` of `Box[T]`, the payload of `Some`, a parameter or result `T` of a method
//! of a generic type; a `slice[T]` is one too, being a `byte[]` at `Byte`, D1521).  A value written to such a slot, or read from it, therefore changes representation at the
//! node that does it: a primitive is boxed, a reference read back needs a `checkcast`.  This pass makes every such
//! crossing a node, so the backend decides each cast from a type on a node, not from inference:
//!
//!   - `XConvert(CvUnerase, e)`: the value `e` was read out of an erased slot (a field of a generic type, the result of
//!     a call whose declared result is a type parameter, an element of a list or map); the node has `e`'s type.
//!   - `XConvert(CvErase, e)`: the value `e` is written to an erased slot (an argument of a construction, a `.copy`,
//!     a field assignment or a call whose declared parameter is a type parameter, an element of a list literal or
//!     a list or map element assignment); the node has `e`'s type.
//!
//! A slot whose declared type merely mentions a type parameter (`items: List[T]`) is one JVM class at every
//! instantiation and is left alone, and so is a use that is still generic (`self.value` inside a member of
//! `Box[T]` has type `T`, the slot's own).  The pass runs after `Tir.Mono` under the JVM's policy, which leaves the
//! generic types in place, is idempotent on its own output and is verified by `Lyric.Tir.Verify` (`CvErase` and
//! `CvUnerase` keep the operand's type).  A pattern is not an expression, so a `TpCtor` or `TpRecord` sub-pattern
//! over an erased payload slot is unerased by the lowering from the same declared field types.
package Lyric.Tir.Erase

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Build
import Lyric.Tir.Walk

/// Whether a slot declared as `t` holds an `Object` on the JVM: a bare type parameter, or a nullable one.
pub func erasesToObject(t: in Ty): Bool {
  match t {
    case TParam(_, _) -> true
    case TNullable(inner) -> erasesToObject(inner)
    // A `slice[T]` is a `byte[]` at `T = Byte` and an `Object[]` at any other `T`, so its slot is an `Object` too (D1521).
    case TSlice(el) -> match el { case TParam(_, _) -> true; case _ -> false }
    case _ -> false
  }
}

/// Whether a value of type `t` is itself an erased value: it is a type parameter still, so nothing is to be cast.
func stillErased(t: in Ty): Bool {
  erasesToObject(t)
}

record ECtx {
  entries: Map[Int, TSymEntry]
  nextNode: List[Int]
}

func firstEraseNodeId(): Int {
  910000000
}

func eNode(c: in ECtx): NodeId {
  val n = c.nextNode[0]
  c.nextNode[0] = n + 1
  NodeId(id = n)
}

/// The declared type of field `index` of `owner`, when the entry is known and has it.
func declaredFieldTy(c: in ECtx, owner: in SymbolId, index: in Int): Option[Ty] {
  match mapGet(c.entries, owner.id) {
    case Some(en) -> if index >= 0 and index < en.fields.count { Some(value = en.fields[index].ty) } else { None }
    case None -> None
  }
}

func isMarkedAs(e: in TExpr, erase: in Bool): Bool {
  match e.kind {
    case XConvert(CvErase, _) -> erase
    case XConvert(CvUnerase, _) -> not erase
    case _ -> false
  }
}

func wrapMark(c: in ECtx, erase: in Bool, e: in TExpr): TExpr {
  if isMarkedAs(e, erase) {
    return e
  }
  val k: ConvKind = if erase { CvErase } else { CvUnerase }
  TExpr(id = eNode(c), ty = e.ty, span = e.span, kind = XConvert(kind = k, inner = e))
}

/// `e`, written to a slot declared as `declared`: marked when the slot is erased and the value is not itself.
func erasedWrite(c: in ECtx, declared: in Ty, e: in TExpr): TExpr {
  if erasesToObject(declared) and not stillErased(e.ty) {
    return wrapMark(c, true, e)
  }
  e
}

/// `e`, read from a slot declared as `declared` at the type `e.ty`: marked when the slot is erased and the type is not.
func erasedRead(c: in ECtx, declared: in Ty, e: in TExpr): TExpr {
  if erasesToObject(declared) and not stillErased(e.ty) {
    return wrapMark(c, false, e)
  }
  e
}

func eraseArgs(c: in ECtx, params: in List[TParamTy], args: in List[TArg]): List[TArg] {
  val res: List[TArg] = newList()
  var i = 0
  for a in args {
    match a {
      case TArgIn(v) -> {
        if i < params.count {
          res.add(TArgIn(value = erasedWrite(c, params[i].ty, v)))
        } else {
          res.add(a)
        }
      }
      case _ -> res.add(a)
    }
    i = i + 1
  }
  res
}

/// The declared signature of the callee, when it has one that can mention a type parameter of its owner.
func calleeSig(c: in ECtx, callee: in Callee): Option[TSig] {
  match callee {
    case Direct(sym, _) -> match mapGet(c.entries, sym.id) { case Some(en) -> en.sig; case None -> None }
    case Interface(_, _, method, _) -> match mapGet(c.entries, method.id) { case Some(en) -> en.sig; case None -> None }
    case _ -> None
  }
}

func eraseCall(c: in ECtx, e: in TExpr, callee: in Callee, args: in List[TArg]): TExpr {
  match calleeSig(c, callee) {
    case None -> e
    case Some(sg) -> {
      val args1 = eraseArgs(c, sg.params, args)
      val call = TExpr(id = e.id, ty = e.ty, span = e.span, kind = XCall(callee = callee, args = args1))
      erasedRead(c, sg.ret, call)
    }
  }
}

func eraseConstruct(c: in ECtx, e: in TExpr, sym: in SymbolId, fields: in List[TExpr]): TExpr {
  match mapGet(c.entries, sym.id) {
    case None -> e
    case Some(en) -> {
      val res: List[TExpr] = newList()
      var i = 0
      for f in fields {
        if i < en.fields.count {
          res.add(erasedWrite(c, en.fields[i].ty, f))
        } else {
          res.add(f)
        }
        i = i + 1
      }
      TExpr(id = e.id, ty = e.ty, span = e.span, kind = XConstruct(sym = sym, fields = res))
    }
  }
}

func eraseCopy(c: in ECtx, e: in TExpr, base: in TExpr, updates: in List[TFieldUpdate]): TExpr {
  val us: List[TFieldUpdate] = newList()
  for u in updates {
    match declaredFieldTy(c, u.field.owner, u.field.index) {
      case Some(t) -> us.add(TFieldUpdate(field = u.field, value = erasedWrite(c, t, u.value)))
      case None -> us.add(u)
    }
  }
  TExpr(id = e.id, ty = e.ty, span = e.span, kind = XCopy(base = base, updates = us))
}

func isCollectionIndex(how: in IndexKind): Bool {
  match how {
    case IkList -> true
    case IkSlice -> true
    case IkMap -> true
    case _ -> false
  }
}

/// The node `e` after its children were rewritten.
func eraseNode(c: in ECtx, e: in TExpr): TExpr {
  match e.kind {
    case XField(_, f) -> match declaredFieldTy(c, f.owner, f.index) {
      case Some(t) -> erasedRead(c, t, e)
      case None -> e
    }
    case XCall(callee, args) -> eraseCall(c, e, callee, args)
    case XConstruct(sym, fields) -> eraseConstruct(c, e, sym, fields)
    case XCopy(base, updates) -> eraseCopy(c, e, base, updates)
    case XIndex(_, _, how) -> if isCollectionIndex(how) and not stillErased(e.ty) { wrapMark(c, false, e) } else { e }
    case XListLit(elems) -> {
      val res: List[TExpr] = newList()
      for x in elems {
        res.add(if stillErased(x.ty) { x } else { wrapMark(c, true, x) })
      }
      TExpr(id = e.id, ty = e.ty, span = e.span, kind = XListLit(elems = res))
    }
    case XAssign(place, op, value) -> match place.kind {
      case PlField(_, f) -> match declaredFieldTy(c, f.owner, f.index) {
        case Some(t) -> TExpr(
          id = e.id,
          ty = e.ty,
          span = e.span,
          kind = XAssign(
            place = place,
            op = op,
            value = erasedWrite(
              c,
              t,
              value
            )
          )
        )
        case None -> e
      }
      case PlIndex(_, _, how) -> if isCollectionIndex(how) and not stillErased(value.ty) {
        TExpr(id = e.id, ty = e.ty, span = e.span, kind = XAssign(place = place, op = op, value = wrapMark(c, true, value)))
      } else {
        e
      }
      case _ -> e
    }
    case _ -> e
  }
}

/// A marker an earlier run left is its own answer: nothing below it is visited again, so the pass is idempotent.
func skipMarked(e: in TExpr): Option[TExpr] {
  match e.kind {
    case XConvert(CvErase, _) -> Some(value = e)
    case XConvert(CvUnerase, _) -> Some(value = e)
    case _ -> None
  }
}

/// `d` with every crossing of an erased slot marked; `nn` holds the next fresh node id of the package, shared by its functions.
pub func eraseFn(entries: in Map[Int, TSymEntry], nn: in List[Int], d: in TFnDecl): TFnDecl {
  val body = match d.body { case Some(b) -> b; case None -> return d }
  val c = ECtx(entries = entries, nextNode = nn)
  val w = newWalker(pre = { e: TExpr -> skipMarked(e) }, post = { e: TExpr -> eraseNode(c, e) })
  d.copy(body = Some(value = walkExpr(w, body)))
}

/// The symbol entries of every package of the bundle, by symbol id.
pub func bundleEntries(bundle: in List[PackageBuild]): Map[Int, TSymEntry] {
  val res: Map[Int, TSymEntry] = newMap()
  for pb in bundle {
    for en in pb.pkg.symbols {
      res.add(en.sym.id, en)
    }
  }
  res
}

/// `bundle` with the erased slots of every function marked.  Run it on the output of `Tir.Mono` under the JVM policy.
pub func eraseBundle(bundle: in List[PackageBuild]): List[PackageBuild] {
  val entries = bundleEntries(bundle)
  val res: List[PackageBuild] = newList()
  for pb in bundle {
    val nn: List[Int] = newList()
    nn.add(firstEraseNodeId())
    val fns: List[TFnDecl] = newList()
    for f in pb.pkg.funcs {
      fns.add(eraseFn(entries, nn, f))
    }
    val wires = mapWires(pb.pkg.wires, { f: TFnDecl -> eraseFn(entries, nn, f) })
    val vals = mapModuleVals(pb.pkg.vals, { f: TFnDecl -> eraseFn(entries, nn, f) })
    res.add(
      PackageBuild(
        pkg = TPackage(
          name = pb.pkg.name,
          symbols = pb.pkg.symbols,
          funcs = fns,
          impls = pb.pkg.impls,
          vals = vals,
          wires = wires,
          types = pb.pkg.types,
          externFuncs = pb.pkg.externFuncs,
          configs = pb.pkg.configs
        ),
        failed = pb.failed,
        total = pb.total,
        built = pb.built,
        names = pb.names,
        cases = pb.cases,
        uncovered = pb.uncovered,
        eqFns = pb.eqFns,
        fieldDefaults = pb.fieldDefaults,
        sites = pb.sites
      )
    )
  }
  res
}
