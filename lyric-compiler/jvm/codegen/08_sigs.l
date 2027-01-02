//! jvm/codegen/08_sigs.l - Jvm.Codegen: the signatures of the functions, methods, values and wire members of a build,
//! derived from the typed IR's declarations (docs/70 phase 4, #8894, D1625).
//!
//! The declarations are `TPackage` for the packages of the build and `Lyric.Iface.typeDeclsOfIface` for restored and
//! prebuilt ones.  A declaration is found by the span of its source (a package of the build), else by its name and
//! parameter count (a restored package's, a synthesised one, an `extern func`).  An `impl` member with no body of its
//! own takes the signature of the interface member it implements, instantiated with the `impl`'s arguments.
package Jvm.Codegen

import Std.Core
import Std.Collections
import Std.String
import Lyric.Parser
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Mono.{instantiateTypeDecl}
import Jvm.Lowering
import Lyric.Lexer as Lex
import Lyric.Lexer.{Span}
import Lyric.Iface.{IfTypeDecls}

/// One declared signature, over the typed IR's types.  `names` and `modes` are parallel to `tys`.
pub record JvmSigSpec {
  name: String
  names: List[String]
  modes: List[TMode]
  tys: List[Ty]
  ret: Ty
  isGenerator: Bool
}

/// An `impl` of an interface by a class: the interface and its arguments.
pub record JvmImplRow {
  iface: SymbolId
  args: List[Ty]
}

/// The class of an `impl`'s interface; `isHost` when it is a host (`extern type`) interface.
pub record JvmImplIface {
  cls: String
  isHost: Bool
}

/// A function a call can name: the JVM path of the package class that holds it and its signature.
pub record JvmFnRef {
  owner: String
  spec: JvmSigSpec
  /// The parameters of a C binding (`extern func`) that its method takes as addresses (D158, D229).
  addressParams: List[Int] = newList()
}

/// The signatures of a build, keyed by the JVM path of the declaring package.
pub record JvmSigs {
  /// Every function, `extern func` included, by its symbol id: what a call links to.
  bySym: Map[Int, JvmFnRef]
  /// A restored package's `func Type.name`, by the DefPath key its interface declares it under (D1492), which is not the
  /// key the checker calls it by.
  byMemberKey: Map[String, JvmFnRef]
  /// The members types declare in their bodies, by symbol id.
  typeMembers: Map[Int, JvmSigSpec]
  /// The interface of the `impl` block that declares each `impl` member, by the member's symbol id.
  implMemberIfaces: Map[Int, SymbolId]
  /// The factory methods of each `wire` block (`bootstrap` and an accessor per exposed binding), keyed `<path>|<wire>|<method>`.
  wireCalls: Map[String, JvmSigSpec]
  bySpan: Map[String, List[JvmSigSpec]]
  byName: Map[String, List[JvmSigSpec]]
  vals: Map[String, Ty]
  wireMembers: Map[String, Ty]
  configFields: Map[String, Ty]
  impls: Map[String, List[JvmImplRow]]
  /// The interfaces of the `impl` blocks of the build's packages, keyed by the block's source position.
  implsBySpan: Map[String, List[SymbolId]]
  /// The problems met while reading a signature, reported by the bridge as build errors.
  errors: List[String]
}

pub func newJvmSigs(): JvmSigs {
  JvmSigs(
    bySym = newMap(),
    byMemberKey = newMap(),
    typeMembers = newMap(),
    implMemberIfaces = newMap(),
    wireCalls = newMap(),
    bySpan = newMap(),
    byName = newMap(),
    vals = newMap(),
    wireMembers = newMap(),
    configFields = newMap(),
    impls = newMap(),
    implsBySpan = newMap(),
    errors = newList()
  )
}

func spanIndexKey(pkg: in String, sp: in Span): String {
  pkg + "|" + toString(sp.startPos.fileId) + ":" + Lex.spanKey(sp)
}

func addSpec(into: in Map[String, List[JvmSigSpec]], key: in String, spec: in JvmSigSpec): Unit {
  match mapGet(into, key) {
    case Some(l) -> l.add(spec)
    case None -> {
      val l: List[JvmSigSpec] = newList()
      l.add(spec)
      into.add(key, l)
    }
  }
}

/// Where the parameter list that ends `key` starts, or the length of `key` when it has none.
func parameterListStart(key: in String): Int {
  if not key.endsWith(")") {
    return key.length
  }
  var depth = 0
  var i = key.length - 1
  while i >= 0 {
    if key[i] == ')' {
      depth = depth + 1
    } else if key[i] == '(' {
      depth = depth - 1
      if depth == 0 {
        return i
      }
    }
    i = i - 1
  }
  key.length
}

/// The name a DefPath key declares: its last segment without the parameter list, the type arguments or the mark of a
/// dot-named function.
func declaredNameOfKey(key: in String): String {
  // The parameter list is the last parenthesised group: an `impl` key spells its interface in one too
  // (`Pkg::Target::$impl(Iface)::name(P)`).
  var head = substring(key, 0, parameterListStart(key))
  match lastIndexOf(head, "::") {
    case Some(at) -> head = head.substring(at + 2, head.length - at - 2)
    case None -> ()
  }
  match indexOf(head, "[") {
    case Some(at) -> head = substring(head, 0, at)
    case None -> ()
  }
  val mark = dottedSegmentMark()
  if head.endsWith(mark) {
    head = head.substring(0, head.length - mark.length)
  }
  head
}

func specName(interner: in DefPathInterner, sym: in SymbolId): String {
  match defPathKeyOf(interner, sym) {
    case Some(k) -> declaredNameOfKey(k)
    case None -> ""
  }
}

func specOfFn(name: in String, f: in TFnDecl): JvmSigSpec {
  val names: List[String] = newList()
  val modes: List[TMode] = newList()
  val tys: List[Ty] = newList()
  for p in f.params {
    names.add(p.local.name)
    modes.add(p.mode)
    tys.add(p.local.ty)
  }
  JvmSigSpec(name = name, names = names, modes = modes, tys = tys, ret = f.ret, isGenerator = f.isGenerator)
}

func specOfMember(name: in String, ps: in List[TMemberParam], ret: in Ty): JvmSigSpec {
  val names: List[String] = newList()
  val modes: List[TMode] = newList()
  val tys: List[Ty] = newList()
  for p in ps {
    names.add(p.name)
    modes.add(p.mode)
    tys.add(p.ty)
  }
  JvmSigSpec(name = name, names = names, modes = modes, tys = tys, ret = ret, isGenerator = false)
}

/// The JVM class an `impl` of `target` puts its members on, when the target names a declared type.
func implTargetClass(headers: in JvmHeaders, target: in Ty): Option[String] {
  match target {
    case TNamed(sym, args) -> match mapGet(headers.byId, sym.id) {
      case Some(h) -> Some(value = jvmClassOfType(h, args))
      case None -> None
    }
    case _ -> None
  }
}

func addImplRow(headers: in JvmHeaders, target: in Ty, iface: in SymbolId, args: in List[Ty]): Unit {
  match implTargetClass(headers, target) {
    case Some(cls) -> {
      val row = JvmImplRow(iface = iface, args = args)
      match mapGet(headers.sigs.impls, cls) {
        case Some(l) -> l.add(row)
        case None -> {
          val l: List[JvmImplRow] = newList()
          l.add(row)
          headers.sigs.impls.add(cls, l)
        }
      }
    }
    case None -> ()
  }
}

func addImplSpan(headers: in JvmHeaders, key: in String, iface: in SymbolId): Unit {
  match mapGet(headers.sigs.implsBySpan, key) {
    case Some(l) -> l.add(iface)
    case None -> {
      val l: List[SymbolId] = newList()
      l.add(iface)
      headers.sigs.implsBySpan.add(key, l)
    }
  }
}

/// The interface an `impl` block of the package `pkg` names, as the typed IR resolved it: its class, and whether it is
/// a host interface.  Several blocks share a position only when the compiler synthesised them, and are then told apart
/// by the interface's name as written.  `None` when the typed IR has no row, or the interface no declaration.
pub func jvmImplIface(headers: in JvmHeaders, pkg: in String, decl: in ImplDecl): Option[JvmImplIface] {
  match mapGet(headers.sigs.implsBySpan, spanIndexKey(pkg, decl.span)) {
    case Some(ifaces) -> {
      val written = if decl.iface.head.segments.count > 0 {
        decl.iface.head.segments[decl.iface.head.segments.count - 1]
      } else {
        ""
      }
      for sym in ifaces {
        match mapGet(headers.byId, sym.id) {
          case Some(h) -> if ifaces.count == 1 or h.decl.name == written { return Some(value = implIfaceOfHeader(h)) }
          case None -> ()
        }
      }
      None
    }
    case None -> None
  }
}

func implIfaceOfHeader(h: in JvmHeaderType): JvmImplIface {
  match h.decl.kind {
    case TdExtern(host) -> JvmImplIface(cls = stripClrAritySuffix(host).replace(".", "/"), isHost = true)
    case _ -> JvmImplIface(cls = h.cls, isHost = false)
  }
}

/// The JVM path of the package `sym` is declared in, read from its definition path (a package of the build is labelled
/// by its file, not by its name).
func declaringPath(interner: in DefPathInterner, sym: in SymbolId): String {
  match defPathKeyOf(interner, sym) {
    case Some(k) -> match indexOf(k, "::") {
      case Some(at) -> substring(k, 0, at).replace(".", "/")
      case None -> k.replace(".", "/")
    }
    case None -> ""
  }
}

func isSelfTy(t: in Ty): Bool {
  match t {
    case TParam(_, i) -> i == selfParamIndex()
    case _ -> false
  }
}

/// `spec` with `Self` where the member's own declaration in its type writes it: a method of a type's body that names
/// `Self` is declared with an `Object` slot (the function behind it has the implementing type substituted), which is what
/// a consumer of the built library, reading only the type's declaration, calls.
func overlaySelf(spec: in JvmSigSpec, member: in JvmSigSpec): JvmSigSpec {
  val offset = spec.tys.count - member.tys.count
  val tys: List[Ty] = newList()
  var i = 0
  while i < spec.tys.count {
    val j = i - offset
    tys.add(if j >= 0 and isSelfTy(member.tys[j]) { member.tys[j] } else { spec.tys[i] })
    i = i + 1
  }
  spec.copy(tys = tys, ret = if isSelfTy(member.ret) { member.ret } else { spec.ret })
}

func addFnSpec(headers: in JvmHeaders, interner: in DefPathInterner, f: in TFnDecl): Unit {
  val name = specName(interner, f.sym)
  val spec = match mapGet(headers.sigs.typeMembers, f.sym.id) {
    case Some(m) -> overlaySelf(specOfFn(name, f), m)
    case None -> specOfFn(name, f)
  }
  val path = declaringPath(interner, f.sym)
  addSpec(headers.sigs.bySpan, spanIndexKey(path, f.span), spec)
  addSpec(headers.sigs.byName, path + "|" + name, spec)
  headers.sigs.bySym.add(f.sym.id, JvmFnRef(owner = path, spec = spec))
}

/// Records an `extern func` (`@library`, emitted as a function of its package's class).
func addExternFuncSpec(headers: in JvmHeaders, path: in String, x: in TExternFuncDecl): Unit {
  val spec = specOfMember(x.name, x.params, x.ret)
  addSpec(headers.sigs.byName, path + "|" + x.name, spec)
  val addresses: List[Int] = newList()
  var i = 0
  while i < x.params.count {
    if passedAsAddress(x.params[i].ty) {
      addresses.add(i)
    }
    i = i + 1
  }
  headers.sigs.bySym.add(x.sym.id, JvmFnRef(owner = path, spec = spec, addressParams = addresses))
}

/// Whether a C binding passes a value of type `t` as an address: its userdata, or a callback (a function type with a
/// `NativeUserdata` slot, or a trailing `NativePtr[Byte]`), as `Lyric.Pipeline.pipeCBindingsToFuncs` decides for the
/// method it emits.
func passedAsAddress(t: in Ty): Bool {
  match t {
    case TFunc(ps, _, _) -> {
      var i = 0
      while i < ps.count {
        match ps[i].ty {
          case TExtern(h) -> if h.name == "lyric.native.NativeUserdata" { return true }
          case _ -> ()
        }
        i = i + 1
      }
      ps.count > 0 and isUserdataSlotTy(ps[ps.count - 1].ty)
    }
    case _ -> isUserdataSlotTy(t)
  }
}

/// The methods of the factory class of the wire `w` (`lowerWire`): `bootstrap` takes the `@provided` members in order, and
/// each exposed member has an accessor.
func addWireCallSpecs(headers: in JvmHeaders, path: in String, w: in TWireDecl): Unit {
  val names: List[String] = newList()
  val modes: List[TMode] = newList()
  val tys: List[Ty] = newList()
  for m in w.members {
    match m.kind {
      case TwProvided -> {
        names.add(m.name)
        modes.add(TMIn)
        tys.add(m.ty)
      }
      case _ -> ()
    }
  }
  val prefix = path + "|" + w.name + "|"
  headers.sigs.wireCalls.add(
    prefix + "bootstrap",
    JvmSigSpec(name = "bootstrap", names = names, modes = modes, tys = tys, ret = tyUnit(), isGenerator = false)
  )
  for m in w.members {
    if listContains(w.exposes, m.name) {
      headers.sigs.wireCalls.add(prefix + m.name, specOfMember(m.name, newList(), m.ty))
    }
  }
}

/// Adds the signatures of a package of the build.  `bodiless` holds its functions with no body (`@axiom`), which are
/// not part of `pkg`.
pub func addJvmPackageSigs(
  headers: in JvmHeaders,
  interner: in DefPathInterner,
  pkg: in TPackage,
  bodiless: in List[TFnDecl],
): Unit {
  for f in pkg.funcs {
    addFnSpec(headers, interner, f)
  }
  for f in bodiless {
    addFnSpec(headers, interner, f)
  }
  for x in pkg.externFuncs {
    addExternFuncSpec(headers, declaringPath(interner, x.sym), x)
  }
  for v in pkg.vals {
    headers.sigs.vals.add(declaringPath(interner, v.sym) + "|" + v.name, v.ty)
  }
  for w in pkg.wires {
    val path = declaringPath(interner, w.sym)
    for m in w.members {
      headers.sigs.wireMembers.add(path + "|" + w.name + "|" + m.name, m.ty)
    }
    addWireCallSpecs(headers, path, w)
  }
  for c in pkg.configs {
    for f in c.fields {
      headers.sigs.configFields.add(declaringPath(interner, f.sym) + "|" + c.name + "|" + f.name, f.ty)
    }
  }
  for im in pkg.impls {
    addImplRow(headers, im.target, im.iface, im.ifaceArgs)
    addImplSpan(headers, spanIndexKey(declaringPath(interner, im.sym), im.span), im.iface)
    for m in im.members {
      headers.sigs.implMemberIfaces.add(m.id, im.iface)
    }
  }
}

/// Adds the signatures a restored or prebuilt package's interface records.
pub func addJvmRestoredSigs(
  headers: in JvmHeaders,
  interner: in DefPathInterner,
  pkgName: in String,
  decls: in IfTypeDecls,
): Unit {
  val path = pkgName.replace(".", "/")
  for f in decls.funcs {
    val spec = specOfMember(f.name, f.params, f.ret)
    addSpec(headers.sigs.byName, path + "|" + f.name, spec)
    val fnRef = JvmFnRef(owner = path, spec = spec)
    headers.sigs.bySym.add(f.sym.id, fnRef)
    match defPathKeyOf(interner, f.sym) {
      case Some(k) -> headers.sigs.byMemberKey.add(k, fnRef)
      case None -> ()
    }
  }
  for x in decls.externFuncs {
    addExternFuncSpec(headers, path, x)
  }
  for v in decls.values {
    headers.sigs.vals.add(path + "|" + v.name, v.ty)
  }
  for im in decls.impls {
    addImplRow(headers, im.target, im.iface, im.ifaceArgs)
  }
}

/// Whether the parameters of `spec` are those of `decl`: the typed IR gives an `impl` member its receiver even when it
/// is not written.
func sameParamCount(s: in JvmSigSpec, decl: in FunctionDecl): Bool {
  if s.tys.count == decl.params.count {
    return true
  }
  s.names.count > 0 and s.names[0] == "self" and s.tys.count - 1 == stripLeadingSelfParam(decl.params).count
}

/// The signature of the function or method `decl` of the package `pkg`, found by its source and name, else by its name
/// and parameter count.  The second lookup, for declarations with no source span in the typed IR (restored, synthesised
/// and `extern func`), cannot meet two overloads: each overload of a name is specialised under a name of its own
/// (docs/01, "Functions of one name").  `None` when the typed IR declares none.
func jvmFindSpec(headers: in JvmHeaders, pkg: in String, decl: in FunctionDecl): Option[JvmSigSpec] {
  match mapGet(headers.sigs.bySpan, spanIndexKey(pkg, decl.span)) {
    case Some(l) -> {
      val wanted = lastSegmentOfDotted(decl.name)
      for s in l {
        if (s.name == decl.name or s.name == wanted) and sameParamCount(s, decl) {
          return Some(value = s)
        }
      }
    }
    case None -> ()
  }
  match mapGet(headers.sigs.byName, pkg + "|" + decl.name) {
    case Some(l) -> {
      for s in l {
        if sameParamCount(s, decl) {
          return Some(value = s)
        }
      }
      None
    }
    case None -> None
  }
}

func lastSegmentOfDotted(name: in String): String {
  match lastIndexOf(name, ".") {
    case Some(at) -> name.substring(at + 1, name.length - at - 1)
    case None -> name
  }
}

/// A signature in JVM types: the parameters and the result.
pub record JvmSigTypes {
  params: List[JvmType]
  ret: JvmType
}

/// The owner, method name and signature of the function `sym`, as its package's class declares it.
pub record JvmFnCall {
  owner: String
  name: String
  types: JvmSigTypes
}

/// The function `sym` of the build or of a restored package.  `None` for a symbol that declares no function.
pub func jvmFnCall(headers: in JvmHeaders, sym: in Int): Option[JvmFnCall] {
  match mapGet(headers.sigs.bySym, sym) {
    case Some(r) -> Some(value = jvmFnCallOf(headers, r))
    case None -> None
  }
}

/// The restored `func Type.name` whose interface declares it under `memberKey`.
pub func jvmMemberKeyCall(headers: in JvmHeaders, memberKey: in String): Option[JvmFnCall] {
  match mapGet(headers.sigs.byMemberKey, memberKey) {
    case Some(r) -> Some(value = jvmFnCallOf(headers, r))
    case None -> None
  }
}

func jvmFnCallOf(headers: in JvmHeaders, r: in JvmFnRef): JvmFnCall {
  val types = jvmTypesOfSpec(headers, r.spec, false)
  for i in r.addressParams {
    types.params[i] = JLong
  }
  JvmFnCall(owner = r.owner, name = jvmDotMethodNameFromDeclName(r.spec.name), types = types)
}

/// The method `method` of the factory class of the wire `wire` of the package at `path`.
pub func jvmWireCall(headers: in JvmHeaders, path: in String, wire: in String, method: in String): Option[JvmFnCall] {
  match mapGet(headers.sigs.wireCalls, path + "|" + wire + "|" + method) {
    case Some(spec) -> Some(
      value = JvmFnCall(
        owner = path + "/" + wire,
        name = method,
        types = jvmTypesOfSpec(headers, spec, false)
      )
    )
    case None -> None
  }
}

/// A member's `slice[T]` over a type parameter is an `Object` slot (D1521); elsewhere the slot is as `jvmSigTy`.
func sigSlotTy(headers: in JvmHeaders, t: in Ty, erased: in Bool): JvmType {
  match t {
    case TSlice(el) -> if erased {
      match el {
        case TParam(_, _) -> jvmObjectTy()
        case _ -> jvmSigTy(headers, t)
      }
    } else {
      jvmSigTy(headers, t)
    }
    case _ -> jvmSigTy(headers, t)
  }
}

/// The JVM signature of `spec`.  A member's receiver is no parameter.  A generator's factory returns the generator
/// object.  An `out` or `inout` parameter is its place reference (D183).
func jvmTypesOfSpec(headers: in JvmHeaders, spec: in JvmSigSpec, isMember: in Bool): JvmSigTypes {
  val params: List[JvmType] = newList()
  var i = if isMember and spec.names.count > 0 and spec.names[0] == "self" { 1 } else { 0 }
  while i < spec.tys.count {
    val elem = unitStorageType(sigSlotTy(headers, spec.tys[i], isMember))
    params.add(match spec.modes[i] { case TMIn -> elem; case _ -> holderParamType(elem) })
    i = i + 1
  }
  val ret = if spec.isGenerator { jvmObjectTy() } else { sigSlotTy(headers, spec.ret, true) }
  JvmSigTypes(params = params, ret = ret)
}

/// Whether `decl` is the function `@library` turns an `extern func` into (D158).
func isCBindingFunc(decl: in FunctionDecl): Bool {
  for a in decl.annotations {
    if a.name.segments.count == 1 and a.name.segments[0] == "__cbinding" {
      return true
    }
  }
  false
}

/// A C binding passes a callback and a userdata parameter as the address it holds (`NativePtr[Byte]` in the function
/// synthesised from it), where the `extern func` it was made from names the callback's function type.
func cBindingParams(decl: in FunctionDecl, types: in JvmSigTypes): JvmSigTypes {
  val params: List[JvmType] = newList()
  var i = 0
  while i < types.params.count {
    params.add(
      match decl.params[i].ty.kind {
        case TGenericApp(head, _) -> if head.segments.count == 1 and head.segments[0] == "NativePtr" {
          JLong
        } else {
          types.params[i]
        }
        case _ -> types.params[i]
      }
    )
    i = i + 1
  }
  JvmSigTypes(params = params, ret = types.ret)
}

/// Whether the typed IR declares `decl`.
pub func jvmDeclaresSig(headers: in JvmHeaders, pkg: in String, decl: in FunctionDecl): Bool {
  isSome(jvmFindSpec(headers, pkg, decl))
}

/// The signature of the free function `decl` of `pkg`.
pub func jvmFuncSigTypes(headers: in JvmHeaders, pkg: in String, decl: in FunctionDecl): Option[JvmSigTypes] {
  match jvmFindSpec(headers, pkg, decl) {
    case Some(s) -> {
      val types = jvmTypesOfSpec(headers, s, false)
      Some(value = if isCBindingFunc(decl) { cBindingParams(decl, types) } else { types })
    }
    case None -> {
      headers.sigs.errors.add(
        "error[J031]: the typed IR declares no signature for the function " + decl.name + " of " + pkg
      )
      None
    }
  }
}

/// The type each parameter of the free function `decl` of `pkg` holds as a value: for an `out` or `inout` parameter,
/// what its place reference refers to.
pub func jvmFuncElemTypes(headers: in JvmHeaders, pkg: in String, decl: in FunctionDecl): Option[List[JvmType]] {
  match jvmFindSpec(headers, pkg, decl) {
    case Some(s) -> {
      val elems: List[JvmType] = newList()
      for t in s.tys {
        elems.add(unitStorageType(sigSlotTy(headers, t, false)))
      }
      Some(value = elems)
    }
    case None -> None
  }
}

/// The types an `@externTarget` body passes to the host and takes from it.  `params` are the parameters' value types,
/// `ret` the function's result slot and `retArg` the result's first type argument (the `T` of `Option[T]` or
/// `Result[T, E]`).
pub record JvmExternSig {
  params: List[JvmType]
  ret: JvmType
  retArg: Option[JvmType]
}

/// The types of the `@externTarget` function `decl` of `pkg`.  A missing signature is reported by `jvmFuncSigTypes`.
pub func jvmExternSigTypes(headers: in JvmHeaders, pkg: in String, decl: in FunctionDecl): Option[JvmExternSig] {
  match jvmFindSpec(headers, pkg, decl) {
    case Some(s) -> {
      val params: List[JvmType] = newList()
      for t in s.tys {
        params.add(unitStorageType(sigSlotTy(headers, t, false)))
      }
      val retArg = match s.ret {
        case TNamed(_, args) -> if args.count > 0 { Some(value = jvmSigTy(headers, args[0])) } else { None }
        case _ -> None
      }
      Some(value = JvmExternSig(params = params, ret = sigSlotTy(headers, s.ret, true), retArg = retArg))
    }
    case None -> None
  }
}

/// The slot of a member of a host interface: a slice is an array of its element's own type.
func hostSigTy(headers: in JvmHeaders, t: in Ty): JvmType {
  match t {
    case TSlice(el) -> JArray(elem = hostSigTy(headers, el))
    case _ -> jvmSigTy(headers, t)
  }
}

/// The signature of the member `decl` of an `impl` of a host interface.
pub func jvmHostMemberSigTypes(headers: in JvmHeaders, pkg: in String, decl: in FunctionDecl): Option[JvmSigTypes] {
  match jvmFindSpec(headers, pkg, decl) {
    case Some(s) -> Some(value = hostSigTypes(headers, s))
    case None -> None
  }
}

func hostSigTypes(headers: in JvmHeaders, s: in JvmSigSpec): JvmSigTypes {
  val params: List[JvmType] = newList()
  var i = if s.names.count > 0 and s.names[0] == "self" { 1 } else { 0 }
  while i < s.tys.count {
    val elem = hostSigTy(headers, s.tys[i])
    params.add(match s.modes[i] { case TMIn -> elem; case _ -> holderParamType(elem) })
    i = i + 1
  }
  JvmSigTypes(params = params, ret = hostSigTy(headers, s.ret))
}

/// The member `name` of the class `cls` with `argc` parameters (its receiver aside), the `nth` of them in declaration
/// order.
func classMemberSpec(
  headers: in JvmHeaders, cls: in String, name: in String, argc: in Int, nth: in Int
): Option[JvmSigSpec] {
  match mapGet(headers.byClass, cls) {
    case Some(h) -> memberSpecIn(h.decl, name, argc, nth)
    // A per-value class of a protected type (`Ring__V3`, #8149) declares the members of the type it was made from.
    case None -> match splitValueSuffix(cls) {
      case Some(part) -> classMemberSpec(headers, part.base, name, argc, nth)
      case None -> None
    }
  }
}

func memberSpecIn(d: in TTypeDecl, name: in String, argc: in Int, nth: in Int): Option[JvmSigSpec] {
  var seen = 0
  for m in d.members {
    if m.name == name and m.params.count == argc {
      if seen == nth {
        return Some(value = specOfMember(name, m.params, m.ret))
      }
      seen = seen + 1
    }
  }
  None
}

/// The member `name` of an interface the class `cls` implements, at the `impl`'s arguments.
func implMemberSpec(headers: in JvmHeaders, cls: in String, name: in String, argc: in Int): Option[JvmSigSpec] {
  match mapGet(headers.sigs.impls, cls) {
    case Some(rows) -> {
      for row in rows {
        match mapGet(headers.byId, row.iface.id) {
          case Some(h) -> match instantiateTypeDecl(h.decl, row.args) {
            case Ok(inst) -> match memberSpecIn(inst, name, argc, 0) {
              case Some(s) -> return Some(value = s)
              case None -> ()
            }
            case Err(e) -> headers.sigs.errors.add("error[J032]: " + h.cls + ": " + e)
          }
          case None -> ()
        }
      }
      None
    }
    case None -> None
  }
}

/// Whether the class `cls` is a JVM interface: an interface, or a union (a sealed interface).
func isIfaceClass(headers: in JvmHeaders, cls: in String): Bool {
  match mapGet(headers.byClass, cls) {
    case Some(h) -> match h.decl.kind { case TdInterface -> true; case TdUnion -> true; case _ -> false }
    case None -> false
  }
}

func isProtectedClass(headers: in JvmHeaders, cls: in String): Bool {
  match mapGet(headers.byClass, cls) {
    case Some(h) -> match h.decl.kind { case TdProtected -> true; case _ -> false }
    case None -> false
  }
}

/// Whether the member `sym` belongs to an `impl` of a host interface, which takes and returns the host's own array
/// types (#5931).
func isHostImplMember(headers: in JvmHeaders, sym: in Int): Bool {
  match mapGet(headers.sigs.implMemberIfaces, sym) {
    case Some(iface) -> match mapGet(headers.byId, iface.id) {
      case Some(h) -> match h.decl.kind { case TdExtern(_) -> true; case _ -> false }
      case None -> false
    }
    case None -> false
  }
}

/// A method as its class declares it.
pub record JvmMethodCall {
  owner: String
  name: String
  types: JvmSigTypes
  isIface: Bool
}

func jvmMethodCallOf(headers: in JvmHeaders, owner: in String, spec: in JvmSigSpec, isIface: in Bool): JvmMethodCall {
  JvmMethodCall(owner = owner, name = spec.name, types = jvmTypesOfSpec(headers, spec, true), isIface = isIface)
}

/// The method `name` of the class `cls` that takes `argc` arguments besides its receiver, called through the symbol
/// `sym`.  `sym` is the member's own declaration: a function of a package of the build (a method with a body, an `impl`
/// member) or a member of a type.  A call the typed IR names by no declaration this build holds (the member of a
/// restored package's `impl`, or of a per-value class of a protected type) is found by its class, name and parameter
/// count.
pub func jvmMethodCall(
  headers: in JvmHeaders, sym: in Int, cls: in String, name: in String, argc: in Int
): Option[JvmMethodCall] {
  // A protected type takes the methods of its `impl` blocks as entries emitted with the interface's own descriptor,
  // which nothing bridges (`buildProtected`), so a call of one takes the interface's signature too: its `Self` is an
  // `Object` slot.
  if isProtectedClass(headers, cls) and not headers.sigs.typeMembers.containsKey(sym) {
    match implMemberSpec(headers, cls, name, argc) {
      case Some(s) -> return Some(value = jvmMethodCallOf(headers, cls, s, false))
      case None -> ()
    }
  }
  match mapGet(headers.sigs.bySym, sym) {
    case Some(r) -> {
      val call = jvmMethodCallOf(headers, cls, r.spec, isIfaceClass(headers, cls))
      if isHostImplMember(headers, sym) {
        return Some(value = call.copy(types = hostSigTypes(headers, r.spec)))
      }
      return Some(value = call)
    }
    case None -> ()
  }
  match mapGet(headers.sigs.typeMembers, sym) {
    case Some(s) -> return Some(value = jvmMethodCallOf(headers, cls, s, isIfaceClass(headers, cls)))
    case None -> ()
  }
  jvmClassMethod(headers, cls, name, argc)
}

/// The method `name` of the class `cls` with `argc` arguments: as the class declares it, else as an interface it
/// implements does.
pub func jvmClassMethod(headers: in JvmHeaders, cls: in String, name: in String, argc: in Int): Option[JvmMethodCall] {
  match classMemberSpec(headers, cls, name, argc, 0) {
    case Some(s) -> Some(value = jvmMethodCallOf(headers, cls, s, isIfaceClass(headers, cls)))
    case None -> match implMemberSpec(headers, cls, name, argc) {
      case Some(s) -> Some(value = jvmMethodCallOf(headers, cls, s, isIfaceClass(headers, cls)))
      case None -> None
    }
  }
}

/// The signature of the method `name` of the class `cls`: from the function behind `decl` (a method with a body), from
/// the class's own declaration, else from the interface an `impl` of the class names.  `params` is the method as
/// written, the receiver included.
pub func jvmMemberSigTypes(
  headers: in JvmHeaders,
  pkg: in String,
  cls: in String,
  name: in String,
  decl: in Option[FunctionDecl],
  params: in List[Param],
  nth: in Int,
): Option[JvmSigTypes] {
  match decl {
    case Some(d) -> match jvmFindSpec(headers, pkg, d) {
      case Some(s) -> return Some(value = jvmTypesOfSpec(headers, s, true))
      case None -> ()
    }
    case None -> ()
  }
  val argc = stripLeadingSelfParam(params).count
  match classMemberSpec(headers, cls, name, argc, nth) {
    case Some(s) -> Some(value = jvmTypesOfSpec(headers, s, true))
    case None -> match implMemberSpec(headers, cls, name, argc) {
      case Some(s) -> Some(value = jvmTypesOfSpec(headers, s, true))
      case None -> {
        headers.sigs.errors.add("error[J031]: the typed IR declares no signature for " + cls + "#" + name)
        None
      }
    }
  }
}

/// The underlying type of the distinct type whose class is `cls`, as a signature declares it.
pub func jvmDistinctUnderlying(headers: in JvmHeaders, cls: in String): Option[JvmType] {
  match mapGet(headers.byClass, cls) {
    case Some(h) -> match h.decl.kind {
      case TdDistinct(underlying) -> Some(value = jvmSigTy(headers, underlying))
      case _ -> None
    }
    case None -> None
  }
}

/// The signature of the C callback trampoline `__lyric_cbt_<f>_<i>` of `pkg` (D158): that of the function type the
/// `extern func` `<f>` declares for its parameter `<i>`, its userdata an address as the trampoline writes it.
pub func jvmCallbackSigTypes(headers: in JvmHeaders, pkg: in String, decl: in FunctionDecl): Option[JvmSigTypes] {
  val trampoline = decl.name
  val prefix = "__lyric_cbt_"
  val rest = trampoline.substring(prefix.length, trampoline.length - prefix.length)
  match lastIndexOf(rest, "_") {
    case Some(at) -> match mapGet(headers.sigs.byName, pkg + "|" + substring(rest, 0, at)) {
      case Some(specs) -> {
        val index = rest.substring(at + 1, rest.length - at - 1)
        for spec in specs {
          var i = 0
          while i < spec.tys.count {
            if toString(i) == index {
              match spec.tys[i] {
                case TFunc(ps, ret, _) -> {
                  val params: List[JvmType] = newList()
                  for p in ps {
                    params.add(jvmSigTy(headers, p.ty))
                  }
                  return Some(value = cBindingParams(decl, JvmSigTypes(params = params, ret = jvmSigTy(headers, ret))))
                }
                case _ -> ()
              }
            }
            i = i + 1
          }
        }
      }
      case None -> ()
    }
    case None -> ()
  }
  headers.sigs.errors.add("error[J031]: the typed IR declares no callback type for " + trampoline + " of " + pkg)
  None
}

/// The type each value of the async generator `decl` of `pkg` has.  A missing signature is reported by
/// `jvmFuncSigTypes`.
pub func jvmGeneratorElemTy(headers: in JvmHeaders, pkg: in String, decl: in FunctionDecl): JvmType {
  match jvmFindSpec(headers, pkg, decl) {
    case Some(s) -> jvmSigTy(headers, s.ret)
    case None -> jvmObjectTy()
  }
}

/// The type of the module value `name` of `pkg`, as its static field declares it.
pub func jvmValSigTy(headers: in JvmHeaders, pkg: in String, name: in String): Option[JvmType] {
  match mapGet(headers.sigs.vals, pkg + "|" + name) {
    case Some(t) -> Some(value = jvmSigTy(headers, t))
    case None -> None
  }
}

/// The type of the field `field` of the `config` block `block` of `pkg`.
pub func jvmConfigFieldSigTy(headers: in JvmHeaders, pkg: in String, block: in String, field: in String): JvmType {
  match mapGet(headers.sigs.configFields, pkg + "|" + block + "|" + field) {
    case Some(t) -> jvmSigTy(headers, t)
    case None -> {
      headers.sigs.errors.add("error[J031]: the typed IR declares no type for the config field " + block + "." + field)
      jvmObjectTy()
    }
  }
}

/// The type of the member `name` of the wire `wire` of `pkg`.
pub func jvmWireMemberSigTy(headers: in JvmHeaders, pkg: in String, wire: in String, name: in String): JvmType {
  match mapGet(headers.sigs.wireMembers, pkg + "|" + wire + "|" + name) {
    case Some(t) -> jvmSigTy(headers, t)
    case None -> {
      headers.sigs.errors.add("error[J031]: the typed IR declares no type for the member " + wire + "." + name)
      jvmObjectTy()
    }
  }
}
