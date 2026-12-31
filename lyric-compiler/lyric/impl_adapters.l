//! Adapters for an `impl` of a local interface for another package's type
//! (#10456, D1657), for `--target dotnet` and `--target jvm`.
//!
//! Neither platform can add an interface to a class another package compiled,
//! so for `impl Greeter for Lib.Tag` this pass appends, before the type check,
//!
//!   pub record __LyricAdapter_Greeter_Tag {
//!     pub __target: Tag
//!   }
//!   impl Greeter for __LyricAdapter_Greeter_Tag {
//!     func greet(): String = self.__target.greet()
//!   }
//!
//! The original `impl` stays: it is what the checker sees `Tag` implement, its
//! bodies run for a direct call on a `Tag`, and the backends emit them as static
//! methods.  A `Tag` converted to `Greeter` becomes an adapter value
//! (`Lyric.Tir.Build`).  The adapter is an ordinary record, so `==` on two
//! interface values compares the wrapped values.  A native build keeps its fat
//! pointer and does not run this pass.
package Lyric.ImplAdapters

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Lexer
import Lyric.Parser
import Lyric.Expand as Expand

/// The prefix every synthesized adapter record's name starts with.
pub val adapterPrefix: String = "__LyricAdapter_"

/// The adapter record's one field, holding the wrapped value.
pub val adapterField: String = "__target"

func isPrimitiveName(n: in String): Bool {
  n == "Int" or n == "Long" or n == "UInt" or n == "ULong" or n == "Nat" or n == "Float" or n == "Double" or n == "Bool" or
    n == "Char" or
    n == "Byte" or
    n == "String" or
    n == "Unit" or
    n == "Never"
}

// The names of the types the package declares, aliases included: an alias `unaliased` leaves as written (a generic one,
// or a cycle) is the package's own, and the checker reports what is wrong with it.
func localTypeNames(file: in SourceFile): Map[String, Bool] {
  val names: Map[String, Bool] = newMap()
  for it in file.items {
    match it.kind {
      case IRecord(d) -> markName(names, d.name)
      case IExposedRec(d) -> markName(names, d.name)
      case IUnion(d) -> markName(names, d.name)
      case IEnum(d) -> markName(names, d.name)
      case IOpaque(d) -> markName(names, d.name)
      case IProtected(d) -> markName(names, d.name)
      case IDistinctType(d) -> markName(names, d.name)
      case IExternType(d) -> markName(names, d.name)
      case IInterface(d) -> markName(names, d.name)
      case ITypeAlias(d) -> markName(names, d.name)
      case _ -> ()
    }
  }
  names
}

// The package's `alias` declarations without type parameters, by name.
func localAliases(file: in SourceFile): Map[String, TypeExpr] {
  val aliases: Map[String, TypeExpr] = newMap()
  for it in file.items {
    match it.kind {
      case ITypeAlias(d) -> if not isSome(d.generics) and not aliases.containsKey(d.name) { aliases.add(d.name, d.rhs) }
      case _ -> ()
    }
  }
  aliases
}

/// `te` with every local `alias` it names replaced by what the alias stands for, so an `impl` for an alias is
/// classified and adapted as an `impl` for the aliased type (#10490).  A cycle of aliases is left as written.
func unaliased(file: in SourceFile, te: in TypeExpr): TypeExpr {
  val aliases = localAliases(file)
  val pkg = Str.joinList(".", file.packageDecl.path.segments)
  val seen: Map[String, Bool] = newMap()
  var cur = te
  while true {
    val name = match cur.kind {
      case TRef(p) -> if p.segments.count > 0 and namesPackage(p, pkg) {
        p.segments[p.segments.count - 1]
      } else {
        ""
      }
      case _ -> ""
    }
    if seen.containsKey(name) {
      return te
    }
    match mapGet(aliases, name) {
      case Some(rhs) -> {
        seen.add(name, true)
        cur = rhs
      }
      case None -> return cur
    }
  }
  cur
}

// True when `p` is unqualified or qualified with `pkg`.
func namesPackage(p: in ModulePath, pkg: in String): Bool {
  val n = p.segments.count
  if n <= 1 {
    return true
  }
  val prefix: List[String] = newList()
  var i = 0
  while i < n - 1 {
    prefix.add(p.segments[i])
    i = i + 1
  }
  Str.joinList(".", prefix) == pkg
}

func markName(names: in Map[String, Bool], name: in String): Unit {
  if not names.containsKey(name) {
    names.add(name, true)
  }
}

func headPath(te: in TypeExpr): Option[ModulePath] {
  match te.kind {
    case TRef(p) -> Some(value = p)
    case TGenericApp(p, _) -> Some(value = p)
    case _ -> None
  }
}

// True when `p` names one of the package's own declarations.
func namesLocal(p: in ModulePath, pkg: in String, locals: in Map[String, Bool]): Bool {
  val n = p.segments.count
  n > 0 and namesPackage(p, pkg) and locals.containsKey(p.segments[n - 1])
}

func localInterface(file: in SourceFile, pkg: in String, p: in ModulePath): Option[InterfaceDecl] {
  val n = p.segments.count
  if n == 0 {
    return None
  }
  val name = p.segments[n - 1]
  for it in file.items {
    match it.kind {
      case IInterface(d) -> if d.name == name {
        val locals: Map[String, Bool] = newMap()
        markName(locals, name)
        if namesLocal(p, pkg, locals) {
          return Some(value = d)
        }
      }
      case _ -> ()
    }
  }
  None
}

func pathOf(name: in String, span: in Span): ModulePath {
  val segs: List[String] = newList()
  segs.add(name)
  ModulePath(segments = segs, span = span)
}

func expr(kind: in ExprKind, span: in Span): Expr = Expr(kind = kind, span = span)

func isSelfType(te: in TypeExpr): Bool {
  match te.kind {
    case TSelf -> true
    case TParen(inner) -> isSelfType(inner)
    case _ -> false
  }
}

func isUnitType(ret: in Option[TypeExpr]): Bool {
  match ret {
    case None -> true
    case Some(te) -> match te.kind {
      case TUnit -> true
      case TRef(p) -> p.segments.count == 1 and p.segments[0] == "Unit"
      case _ -> false
    }
  }
}

// An interface method's signature without its receiver.
record IfaceSig {
  params: List[Param]
  ret: Option[TypeExpr]
  isAsync: Bool
}

// The interface method named `name`: a required method, or a default one.
func interfaceMethod(iface: in InterfaceDecl, name: in String): Option[IfaceSig] {
  for m in iface.members {
    match m {
      case IMSig(sg) -> if sg.name == name {
        return Some(value = IfaceSig(params = withoutReceiver(sg.params), ret = sg.ret, isAsync = sg.isAsync))
      }
      case IMFunc(fn) -> if fn.name == name {
        return Some(value = IfaceSig(params = withoutReceiver(fn.params), ret = fn.ret, isAsync = fn.isAsync))
      }
      case _ -> ()
    }
  }
  None
}

func withoutReceiver(ps: in List[Param]): List[Param] {
  val res: List[Param] = newList()
  var i = 0
  while i < ps.count {
    if not (i == 0 and ps[i].name == "self") {
      res.add(ps[i])
    }
    i = i + 1
  }
  res
}

func targetAccess(of: in Expr, span: in Span): Expr = expr(EMember(receiver = of, memberName = adapterField), span)

// `self.__target.name(args)`, with the interface's `Self` parameters unwrapped
// and a `Self` result wrapped again.
func forwarder(
  fn: in FunctionDecl,
  adapter: in String,
  ifaceParams: in List[Param],
  ifaceRet: in Option[TypeExpr],
  ifaceAsync: in Bool,
): FunctionDecl {
  val span = fn.span
  val implParams = withoutReceiver(fn.params)
  val params: List[Param] = newList()
  val args: List[CallArg] = newList()
  var i = 0
  while i < implParams.count {
    val p = implParams[i]
    val selfTyped = i < ifaceParams.count and isSelfType(ifaceParams[i].ty)
    val dflt = if i < ifaceParams.count { ifaceParams[i].dflt } else { p.dflt }
    params.add(
      p.copy(
        ty = if selfTyped { TypeExpr(kind = TSelf, span = p.ty.span) } else { p.ty },
        dflt = dflt,
        annotations = newList()
      )
    )
    val read = expr(EPath(path = pathOf(p.name, span)), span)
    args.add(CAPositional(expr = if selfTyped { targetAccess(read, span) } else { read }))
    i = i + 1
  }
  val receiver = targetAccess(expr(ESelf, span), span)
  val call0 = expr(ECall(fn = expr(EMember(receiver = receiver, memberName = fn.name), span), args = args), span)
  val call = if fn.isAsync { expr(EAwait(inner = call0), span) } else { call0 }
  val selfRet = match ifaceRet { case Some(te) -> isSelfType(te); case None -> false }
  val result = if selfRet {
    val wrapArgs: List[CallArg] = newList()
    wrapArgs.add(CANamed(name = adapterField, value = call, span = span))
    expr(ECall(fn = expr(EPath(path = pathOf(adapter, span)), span), args = wrapArgs), span)
  } else {
    call
  }
  val stmts: List[Statement] = newList()
  if isUnitType(fn.ret) {
    stmts.add(Statement(kind = SExpr(expr = result), span = span))
  } else {
    stmts.add(Statement(kind = SReturn(value = Some(value = result)), span = span))
  }
  FunctionDecl(
    docComments = newList(),
    annotations = fn.annotations,
    visibility = None,
    isAsync = fn.isAsync or ifaceAsync,
    name = fn.name,
    generics = fn.generics,
    params = params,
    ret = if selfRet { Some(value = TypeExpr(kind = TSelf, span = span)) } else { fn.ret },
    whereClause = fn.whereClause,
    contracts = newList(),
    body = Some(value = FBBlock(block = Block(statements = stmts, span = span))),
    span = span
  )
}

func genericArgs(g: in Option[GenericParams], span: in Span): List[TypeArg] {
  val res: List[TypeArg] = newList()
  match g {
    case None -> ()
    case Some(gp) -> {
      for p in gp.params {
        match p {
          case GPType(name, _) -> res.add(TAType(ty = TypeExpr(kind = TRef(path = pathOf(name, span)), span = span)))
          case GPValue(name, _, _) -> res.add(TAType(ty = TypeExpr(kind = TRef(path = pathOf(name, span)), span = span)))
        }
      }
    }
  }
  res
}

// `taken` holds the names already given: a second `impl` of one interface for one type, at other arguments, gets a
// numbered one (#10491).
func adapterName(ifaceName: in String, target: in ModulePath, taken: in Map[String, Bool]): String {
  val base = adapterPrefix + ifaceName + "_" + Str.joinList("_", target.segments)
  var name = base
  var n = 2
  while taken.containsKey(name) {
    name = base + "__" + toString(n)
    n = n + 1
  }
  taken.add(name, true)
  name
}

// The adapter record and its `impl` for the foreign `impl` `decl`.
func adapterItems(
  decl: in ImplDecl,
  iface: in InterfaceDecl,
  targetHead: in ModulePath,
  span: in Span,
  taken: in Map[String, Bool],
): List[Item] {
  val name = adapterName(iface.name, targetHead, taken)
  val fields: List[RecordMember] = newList()
  fields.add(
    RMField(
      field = FieldDecl(
        docComments = newList(),
        annotations = newList(),
        visibility = Some(value = VisPub(span = span)),
        isMutable = false,
        name = adapterField,
        ty = decl.target,
        dflt = None,
        span = span
      )
    )
  )
  val record0 = RecordDecl(
    name = name,
    generics = decl.generics,
    whereClause = decl.whereClause,
    members = fields,
    span = span
  )
  val args = genericArgs(decl.generics, span)
  val selfKind = if args.count == 0 {
    TRef(path = pathOf(name, span))
  } else {
    TGenericApp(head = pathOf(name, span), args = args)
  }
  val methods: List[ImplMember] = newList()
  for m in decl.members {
    match m {
      case IMplFunc(fn) -> match interfaceMethod(iface, fn.name) {
        // A method the interface does not declare is the original impl's error (T0099).
        case None -> ()
        case Some(sig) -> methods.add(
          IMplFunc(fn = forwarder(fn, name, sig.params, sig.ret, sig.isAsync))
        )
      }
      case IMplAssoc(a) -> methods.add(IMplAssoc(assoc = a))
    }
  }
  val impl0 = ImplDecl(
    generics = decl.generics,
    iface = decl.iface,
    target = TypeExpr(kind = selfKind, span = span),
    whereClause = decl.whereClause,
    members = methods,
    span = span
  )
  val res: List[Item] = newList()
  res.add(
    Item(
      docComments = newList(),
      annotations = newList(),
      visibility = Some(value = VisPub(span = span)),
      kind = IRecord(decl = record0),
      span = span
    )
  )
  res.add(
    Item(docComments = newList(), annotations = newList(), visibility = None, kind = IImpl(decl = impl0), span = span)
  )
  res
}

/// `file` with an adapter appended for each `impl` of one of its own interfaces
/// for a type it does not declare.
pub func adapterRewriteFile(file: in SourceFile): SourceFile {
  val pkg = Str.joinList(".", file.packageDecl.path.segments)
  val locals = localTypeNames(file)
  val items: List[Item] = newList()
  for it in file.items {
    items.add(it)
  }
  val origins: Map[String, Span] = newMap()
  var added = false
  val taken: Map[String, Bool] = newMap()
  for it in file.items {
    match it.kind {
      case IImpl(decl) -> match localInterface(file, pkg, decl.iface.head) {
        case None -> ()
        case Some(iface) -> match headPath(unaliased(file, decl.target)) {
          case None -> ()
          case Some(head) -> {
            val simple = head.segments.count == 1
            if not namesLocal(head, pkg, locals) and not (simple and isPrimitiveName(head.segments[0])) {
              val batch = adapterItems(decl.copy(target = unaliased(file, decl.target)), iface, head, it.span, taken)
              val respanned = Expand.respanGenerated(file, batch, it.span, origins, pass = Expand.implAdaptersPass)
              for g in Expand.respanImplMethods(respanned, it.span, origins, Expand.implAdaptersPass) {
                items.add(g)
              }
              added = true
            }
          }
        }
      }
      case _ -> ()
    }
  }
  if not added {
    return file
  }
  file.copy(items = items)
}

/// Whether `decl`, an `impl` of `file`, names a target type the package does not declare: the managed backends give its
/// members to a holder class of the package as static methods (#10456).
pub func isForeignImplTarget(file: in SourceFile, decl: in ImplDecl): Bool {
  match headPath(unaliased(file, decl.target)) {
    case Some(head) -> {
      val pkg = Str.joinList(".", file.packageDecl.path.segments)
      val simple = head.segments.count == 1
      not namesLocal(head, pkg, localTypeNames(file)) and not (simple and isPrimitiveName(head.segments[0]))
    }
    case None -> false
  }
}
