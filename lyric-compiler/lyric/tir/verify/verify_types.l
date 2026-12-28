//! verify_types.l - Lyric.Tir.Verify: the rules of a package's declarations (docs/70 §6.4, #8894).
//!
//! A backend lays a class out from `TPackage.types` and lowers bodies against `TPackage.symbols`, so besides the
//! rules every type obeys (closed, its symbols defined), a declaration must give the same fields and cases in the
//! same order as the entry bodies were checked against.
package Lyric.Tir.Verify

import Std.Core
import Std.Collections
import Lyric.Symbols
import Lyric.Tir

func verifyDeclTables(c: in Ctx, pkg: in TPackage): Unit {
  val at = NodeId(id = 0)
  val seen: Map[Int, Bool] = newMap()
  for d in pkg.types {
    if seen.containsKey(d.sym.id) {
      report(c, at, "type-decl-unique", "type " + d.name + " (#" + toString(d.sym.id) + ") is declared more than once")
    } else {
      seen.add(d.sym.id, true)
      verifyTypeDecl(c.copy(fnSym = d.sym, tpCount = d.typeParams.count), d)
    }
  }
  val externs: Map[Int, Bool] = newMap()
  for x in pkg.externFuncs {
    val xc = c.copy(fnSym = x.sym, tpCount = 0)
    if externs.containsKey(x.sym.id) {
      report(xc, at, "extern-func-unique", "extern func " + x.name + " is declared more than once")
    } else {
      externs.add(x.sym.id, true)
    }
    if x.symbol == "" {
      report(xc, at, "extern-func-symbol", "extern func " + x.name + " names no symbol")
    }
    checkSignature(xc, x.params, x.ret, "extern func " + x.name)
  }
  val fieldSyms: Map[Int, Bool] = newMap()
  for cfg in pkg.configs {
    for f in cfg.fields {
      val what = "config field " + cfg.name + "." + f.name
      if fieldSyms.containsKey(f.sym.id) {
        report(c, at, "config-field-unique", what + " is declared more than once")
      } else {
        fieldSyms.add(f.sym.id, true)
      }
      checkTy(c, at, f.ty, what)
    }
  }
}

func checkSignature(c: in Ctx, params: in List[TMemberParam], ret: in Ty, what: in String): Unit {
  val at = NodeId(id = 0)
  for p in params {
    checkTy(c, at, p.ty, what + ", parameter " + p.name)
  }
  checkTy(c, at, ret, what + ", result")
}

/// The head of a bound is not looked up: a marker (`Add`) has no declaration, and only a bound may name one (D1310).
func checkTypeParams(c: in Ctx, tps: in List[TTypeParam], what: in String): Unit {
  val at = NodeId(id = 0)
  for tp in tps {
    for b in tp.bounds {
      match b {
        case TNamed(_, args) -> {
          for a in args {
            checkTy(c, at, a, what + ", bound of " + tp.name)
          }
        }
        case _ -> report(c, at, "type-param-bound", what + ": a bound of " + tp.name + " is " + renderTy(b))
      }
    }
    match tp.valueTy {
      case Some(t) -> checkTy(c, at, t, what + ", value parameter " + tp.name)
      case None -> ()
    }
  }
}

func verifyTypeDecl(c: in Ctx, d: in TTypeDecl): Unit {
  val at = NodeId(id = 0)
  val what = "type " + d.name
  var hasFields = false
  var hasCases = false
  var hasMembers = false
  match d.kind {
    case TdRecord(_, _, _) -> {
      hasFields = true
      hasMembers = true
    }
    case TdUnion -> {
      hasCases = true
    }
    case TdEnum -> {
      hasCases = true
    }
    case TdOpaque(hasBody, _, _) -> {
      hasFields = hasBody
    }
    case TdProtected -> {
      hasFields = true
      hasMembers = true
    }
    case TdInterface -> {
      hasMembers = true
    }
    case TdDistinct(under) -> checkTy(c, at, under, what + ", underlying type")
    case TdExtern(_) -> ()
  }
  if (d.fields.count > 0 and not hasFields) or (d.cases.count > 0 and not hasCases) or (d.members.count > 0 and not hasMembers) {
    report(c, at, "type-decl-shape", what + " has fields, cases or members its kind does not declare")
  }
  checkTypeParams(c, d.typeParams, what)
  checkFieldDecls(c, d.fields, what)
  match lookupSym(c, d.sym) {
    case Some(en) -> {
      match en.kind {
        case TSkType -> ()
        case _ -> report(c, at, "type-decl-kind", what + " is declared as a type but its symbol is not one")
      }
      if hasFields {
        checkFieldOrder(c, d.fields, en, what)
      }
    }
    case None -> report(c, at, "symbol-defined", what + " has no symbol #" + toString(d.sym.id) + " in the package")
  }
  verifyCaseDecls(c, d)
  verifyMemberDecls(c, d)
}

func checkFieldDecls(c: in Ctx, fields: in List[TFieldDecl], what: in String): Unit {
  val at = NodeId(id = 0)
  val seen: Map[String, Bool] = newMap()
  for f in fields {
    if seen.containsKey(f.name) {
      report(c, at, "field-unique", what + " declares the field " + f.name + " twice")
    } else {
      seen.add(f.name, true)
    }
    checkTy(c, at, f.ty, what + ", field " + f.name)
  }
}

/// `fields` are the fields of the symbol's entry: the same names and types at the same positions.
func checkFieldOrder(c: in Ctx, fields: in List[TFieldDecl], en: in TSymEntry, what: in String): Unit {
  val at = NodeId(id = 0)
  if fields.count != en.fields.count {
    report(
      c,
      at,
      "field-order",
      what + " declares " + toString(fields.count) + " field(s) but its symbol has " + toString(en.fields.count)
    )
    return
  }
  var i = 0
  while i < fields.count {
    if fields[i].name != en.fields[i].name {
      report(
        c,
        at,
        "field-order",
        what + " declares " + fields[i].name + " as field " + toString(i) + " but its symbol has " + en.fields[i].name
      )
    } else {
      expectTy(c, at, fields[i].ty, en.fields[i].ty, "field-order", what + ", field " + fields[i].name)
    }
    i = i + 1
  }
}

func verifyCaseDecls(c: in Ctx, d: in TTypeDecl): Unit {
  val at = NodeId(id = 0)
  val names: Map[String, Bool] = newMap()
  for k in d.cases {
    val what = "case " + d.name + "." + k.name
    if names.containsKey(k.name) {
      report(c, at, "case-unique", what + " is declared twice")
    } else {
      names.add(k.name, true)
    }
    checkFieldDecls(c, k.fields, what)
    match lookupSym(c, k.sym) {
      case Some(en) -> {
        checkFieldOrder(c, k.fields, en, what)
        var owned = false
        match en.kind {
          case TSkCase -> match en.sig {
            case Some(sg) -> match sg.ret {
              case TNamed(o, _) -> {
                owned = symbolIdEq(o, d.sym)
              }
              case _ -> ()
            }
            case None -> ()
          }
          case _ -> ()
        }
        if not owned {
          report(c, at, "case-owner", what + " has symbol #" + toString(k.sym.id) + ", which is not a case of the type")
        }
      }
      case None -> report(c, at, "symbol-defined", what + " has no symbol #" + toString(k.sym.id) + " in the package")
    }
  }
}

/// A member's symbol needs no entry: an interface method no body calls has none.  Its types are over the type's parameters
/// and its own.
func verifyMemberDecls(c: in Ctx, d: in TTypeDecl): Unit {
  val at = NodeId(id = 0)
  val seen: Map[Int, Bool] = newMap()
  for m in d.members {
    val what = "member " + d.name + "." + m.name
    val mc = c.copy(fnSym = m.sym, tpCount = m.typeParams.count, ownerSym = d.sym, ownerTpCount = d.typeParams.count)
    if seen.containsKey(m.sym.id) {
      report(mc, at, "member-unique", what + " is declared twice")
    } else {
      seen.add(m.sym.id, true)
    }
    checkTypeParams(mc, m.typeParams, what)
    checkSignature(mc, m.params, m.ret, what)
  }
}
