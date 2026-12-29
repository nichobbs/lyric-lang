//! verifier/vcgen_heap.l — what a call may write (#10461).
//! The proof has no heap model, so a value holding a record with `var` fields is a plain term, and a callee that writes
//! one of those fields would leave the caller proving the old value.  A call that may write therefore forgets what the
//! proof knows of every variable holding such a value, and a callee's `ensures:` about such a parameter speak of its
//! value after the call, as for `out`/`inout`.
package Lyric.Verifier

import Std.Core
import Std.Collections
import Lyric.Parser

/// `types` are the declared types whose values a call may write: a record with a `var` field, or a type that holds one.
/// `caseNames` are the union cases, whose construction writes nothing.
pub record HeapInfo {
  pub types: Map[String, Bool]
  pub caseNames: Map[String, Bool]
}

func emptyHeapInfo(): HeapInfo {
  val types: Map[String, Bool] = newMap()
  val caseNames: Map[String, Bool] = newMap()
  HeapInfo(types = types, caseNames = caseNames)
}

func heapInfoOf(file: in SourceFile): HeapInfo {
  val info = emptyHeapInfo()
  for n in ["Some", "Ok", "Err"] {
    info.caseNames.add(n, true)
  }
  val names: List[String] = newList()
  val held: List[List[TypeExpr]] = newList()
  for it in file.items {
    val tys: List[TypeExpr] = newList()
    match it.kind {
      case IRecord(d) -> addMembers(info, d.name, d.members, tys)
      case IExposedRec(d) -> addMembers(info, d.name, d.members, tys)
      case IOpaque(d) -> {
        for m in d.members {
          match m {
            case OMField(f) -> {
              if f.isMutable {
                markWritable(info, d.name)
              }
              tys.add(f.ty)
            }
            case _ -> ()
          }
        }
      }
      case IUnion(d) -> {
        for c in d.cases {
          if not info.caseNames.containsKey(c.name) {
            info.caseNames.add(c.name, true)
          }
          for f in c.fields {
            tys.add(match f { case UFNamed(_, t, _) -> t; case UFPos(t, _) -> t })
          }
        }
      }
      case _ -> ()
    }
    match typeItemName(it) {
      case Some(n) -> {
        names.add(n)
        held.add(tys)
      }
      case None -> ()
    }
  }
  var grew = true
  while grew {
    grew = false
    var i = 0
    while i < names.count {
      if not info.types.containsKey(names[i]) {
        for t in held[i] {
          if typeHoldsWritable(info, t) {
            markWritable(info, names[i])
            grew = true
          }
        }
      }
      i = i + 1
    }
  }
  info
}

func typeItemName(it: in Item): Option[String] {
  match it.kind {
    case IRecord(d) -> Some(value = d.name)
    case IExposedRec(d) -> Some(value = d.name)
    case IOpaque(d) -> Some(value = d.name)
    case IUnion(d) -> Some(value = d.name)
    case _ -> None
  }
}

func addMembers(info: in HeapInfo, name: in String, members: in List[RecordMember], tys: in List[TypeExpr]): Unit {
  for m in members {
    match m {
      case RMField(f) -> {
        if f.isMutable {
          markWritable(info, name)
        }
        tys.add(f.ty)
      }
      case _ -> ()
    }
  }
}

// A type that shadows a built-in name is modelled under `<name>!user`.
func markWritable(info: in HeapInfo, name: in String): Unit {
  if not info.types.containsKey(name) {
    info.types.add(name, true)
    info.types.add(name + "!user", true)
  }
}

func typeHoldsWritable(info: in HeapInfo, te: in TypeExpr): Bool {
  match te.kind {
    case TRef(path) -> info.types.containsKey(path.segments[path.segments.count - 1])
    case TGenericApp(head, args) -> {
      if info.types.containsKey(head.segments[head.segments.count - 1]) {
        return true
      }
      for a in args {
        match a {
          case TAType(t) -> {
            if typeHoldsWritable(info, t) {
              return true
            }
          }
          case _ -> ()
        }
      }
      false
    }
    case TArray(_, elem) -> typeHoldsWritable(info, elem)
    case TSlice(elem) -> typeHoldsWritable(info, elem)
    case TNullable(inner) -> typeHoldsWritable(info, inner)
    case TTuple(elems) -> {
      for e in elems {
        if typeHoldsWritable(info, e) {
          return true
        }
      }
      false
    }
    case TParen(inner) -> typeHoldsWritable(info, inner)
    case _ -> false
  }
}

func sortHoldsWritable(info: in HeapInfo, s: in Sort): Bool {
  match s {
    case SDatatype(name, args) -> {
      if info.types.containsKey(name) {
        return true
      }
      for a in args {
        if sortHoldsWritable(info, a) {
          return true
        }
      }
      false
    }
    case SSlice(e) -> sortHoldsWritable(info, e)
    case SArray(e) -> sortHoldsWritable(info, e)
    case SBuffer(e) -> sortHoldsWritable(info, e)
    case _ -> false
  }
}

// Whether a parameter's value after a call to `decl` may differ from the one passed: an `out`/`inout` parameter, or one
// holding a `var` field when `decl` is not `@pure`.
func paramMayChange(env: in VEnv, decl: in FunctionDecl, mode: in ParamMode, sort: in Sort): Bool {
  match mode {
    case PMIn -> not isPure(decl) and sortHoldsWritable(env.heap, sort)
    case _ -> true
  }
}

// Whether passing `arg` to a parameter of mode `mode` may change the variable it names.
func passesOut(env: in VEnv, decl: in FunctionDecl, mode: in ParamMode, arg: in Expr): Bool {
  match mode {
    case PMIn -> isPlainVarArg(arg) and not isPure(decl) and
      (match rootVarOf(arg) { case Some(n) -> bindingHoldsWritable(env, n); case None -> false })
    case _ -> true
  }
}

func bindingHoldsWritable(env: in VEnv, name: in String): Bool {
  match envLookupSort(name, env) {
    case Some(info) -> sortHoldsWritable(env.heap, info.sort)
    case None -> false
  }
}
