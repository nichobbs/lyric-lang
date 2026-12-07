//! build_carry.l - parameter and field defaults read from the interfaces of the
//! packages a package was built against (docs/70 §6.3, §9.2, D482).  A default
//! is built from its own package's checker tables, so its symbols are that
//! package's; the consumer reads the declaring package's interface with its
//! own `DefPathInterner`, which numbers the default's symbols (and the
//! declarations it names) as the consumer's own.
package Lyric.Tir.Build

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Iface

/// The encoded interfaces of the packages a build was checked against, by package name: those
/// built earlier in the same build (registered as each is built) and those of restored
/// dependencies (registered as the build loads them).  One store is shared by the options of
/// every package of a build.
pub record DepDefaults {
  ifaces: Map[String, slice[Byte]]
}

pub func newDepDefaults(): DepDefaults {
  DepDefaults(ifaces = newMap())
}

/// Make the interface `bytes` of package `pkg` readable to the packages checked after it; a
/// package registered again replaces its earlier interface.
pub func registerInterface(dep: in DepDefaults, pkg: in String, bytes: in slice[Byte]) {
  if dep.ifaces.containsKey(pkg) {
    dep.ifaces.remove(pkg)
  }
  dep.ifaces.add(pkg, bytes)
}

/// The package a DefPath key (`Pkg::segments`) belongs to.
func keyPackage(key: in String): String {
  match key.indexOf("::") {
    case Some(i) -> key.substring(0, i)
    case None -> ""
  }
}

/// The interface of `pkg` read with `it`, cached in `cache` (per consumer: the numbering is
/// the consumer's).
func readDepIface(
  dep: in DepDefaults, cache: in Map[String, Iface], pkg: in String, it: in DefPathInterner
): Option[Iface] {
  match mapGet(cache, pkg) {
    case Some(i) -> return Some(value = i)
    case None -> ()
  }
  val bytes = match mapGet(dep.ifaces, pkg) { case Some(b) -> b; case None -> return None }
  match decodeIface(bytes, it) {
    case Ok(i) -> {
      cache.add(pkg, i)
      Some(value = i)
    }
    case Err(_) -> None
  }
}

/// The default of the parameter or field `name` of the function or record declared at `key`,
/// numbered with `it`, with the declarations it names: None when no interface of the build
/// carries it.
pub func readCarriedDefault(
  dep: in DepDefaults,
  cache: in Map[String, Iface],
  key: in String,
  name: in String,
  it: in DefPathInterner,
): Option[IfDefault] {
  val i = match readDepIface(dep, cache, keyPackage(key), it) { case Some(x) -> x; case None -> return None }
  match paramDefaultWithEntries(i, key, name) {
    case Some(d) -> Some(value = d)
    case None -> fieldDefaultOf(i, key, name)
  }
}

/// The type the `val` or `const` declared at the DefPath `key` was recorded at in the interface of its
/// package, numbered with `it`: the type an unannotated `pub val` has, which the checker does not give a
/// reader in another package of the build (#7777).  None when no interface of the build carries it.
pub func readCarriedValueTy(
  dep: in DepDefaults, cache: in Map[String, Iface], key: in String, it: in DefPathInterner
): Option[Ty] {
  val i = match readDepIface(dep, cache, keyPackage(key), it) { case Some(x) -> x; case None -> return None }
  for d in i.decls {
    if defPathKey(d.path) == key {
      match d.detail {
        case IfDValue(ty, _, _) -> return Some(value = ty)
        case _ -> ()
      }
    }
  }
  None
}

/// What the interface of a dependency says an interface method requires and ensures, for an `impl` in this
/// build (D1170).  `FcUnknown`: no readable interface, no recorded contract for the method, or one that
/// leaves a clause out, so the clauses an `impl` must assert are not all known and it stays on the AST path.
/// `FcNone`: a complete contract with no clause.  `FcKnown`: a complete contract, numbered with the reader's
/// interner.
pub union ForeignClauses {
  case FcUnknown
  case FcNone
  case FcKnown(contracts: IfContracts, names: List[String])
}

/// The contract of the method `name` taking `arity` parameters of the interface declared at the DefPath key
/// `ifaceKey`, read from the interface of its package.
pub func readCarriedMethodContracts(
  dep: in DepDefaults,
  cache: in Map[String, Iface],
  ifaceKey: in String,
  name: in String,
  arity: in Int,
  it: in DefPathInterner,
): ForeignClauses {
  val i = match readDepIface(dep, cache, keyPackage(ifaceKey), it) { case Some(x) -> x; case None -> return FcUnknown }
  val prefix = ifaceKey + "::" + name + "("
  for d in i.decls {
    val key = defPathKey(d.path)
    if key.length >= prefix.length and key.substring(0, prefix.length) == prefix {
      match d.detail {
        case IfDFunc(tps, ps, _, _, _, _, _) -> if ps.count == arity {
          // A generic method's clauses are written over its own type parameters, which the `impl` member does
          // not share a symbol with: left to the AST path.
          if tps.count > 0 {
            return FcUnknown
          }
          match d.contracts {
            case Some(c) -> {
              if not (c.complete and c.postComplete) {
                return FcUnknown
              }
              if c.pre.count == 0 and c.post.count == 0 {
                return FcNone
              }
              if c.paramLocals.count != ps.count {
                return FcUnknown
              }
              val names: List[String] = newList()
              for p in ps {
                names.add(p.name)
              }
              return FcKnown(contracts = c, names = names)
            }
            case None -> return FcUnknown
          }
        }
        case _ -> ()
      }
    }
  }
  FcUnknown
}

/// A generic function of a dependency with the body its interface carries (docs/70 §9.4): the function
/// as a `TFnDecl` over the consumer's symbols, and the declarations its body names.  Its contracts are
/// not in it: they come from the interface's contract (`IfContracts`) and are applied at instantiation.
pub record CarriedBody {
  fn: TFnDecl
  entries: List[TSymEntry]
}

/// The carried body of the function declared at the DefPath `key`, numbered with `it`, the consumer's
/// interner.  None when no interface of the build carries one: the function has no body there, or is
/// not a plain function (a method's implicit receiver is not recorded as a parameter).
pub func readCarriedBody(
  dep: in DepDefaults, cache: in Map[String, Iface], key: in String, it: in DefPathInterner
): Option[CarriedBody] {
  val i = match readDepIface(dep, cache, keyPackage(key), it) { case Some(x) -> x; case None -> return None }
  for d in i.decls {
    if defPathKey(d.path) == key {
      match d.detail {
        case IfDFunc(tps, ps, ret, isAsync, _, _, isGenerator) -> match d.body {
          case Some(b) -> {
            if b.paramLocals.count != ps.count {
              return None
            }
            val params: List[TParamDecl] = newList()
            var k = 0
            while k < ps.count {
              params.add(
                TParamDecl(
                  local = LocalDecl(id = LocalId(id = b.paramLocals[k]), name = ps[k].name, ty = ps[k].ty, mutable = false),
                  mode = ps[k].mode,
                  dflt = None
                )
              )
              k = k + 1
            }
            val fn = TFnDecl(
              sym = internDefPath(it, d.path),
              typeParams = tps,
              params = params,
              ret = ret,
              isAsync = isAsync,
              preconds = newList(),
              postconds = newList(),
              body = Some(value = b.body),
              span = noSourceSpan(),
              isGenerator = isGenerator
            )
            return Some(value = CarriedBody(fn = fn, entries = b.entries))
          }
          case None -> return None
        }
        case _ -> ()
      }
    }
  }
  None
}
