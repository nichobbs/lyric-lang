//! resolve_lookup.l - the §4.3 lookup (docs/70, D313).
//!
//! The functions here are the resolver's only reads of the declaration table.
//! Each takes the fsc of the file the name is written in.
package Lyric.Resolve

import Std.Core
import Std.Collections
import Lyric.Lexer
import Lyric.Parser
import Lyric.Symbols

func useAccepts(nameUse: in NameUse, kind: in SymKind): Bool {
  match nameUse {
    case UseType -> symKindIsType(kind)
    case _ -> true
  }
}

// The newest registration of each declaration named `name`, in registration
// order: a package registered twice (as a source and as a dependency) is one
// DefPath, so one candidate.
func namedDecls(tbl: in DeclTable, name: in String, nameUse: in NameUse): List[Decl] {
  val acc: List[Decl] = newList()
  match mapGet(tbl.byName, name) {
    case None -> ()
    case Some(ixs) -> {
      for ix in ixs {
        val d = tbl.decls[ix]
        match mapGet(tbl.byDecl, toString(d.id.id) + "|" + d.pkg + "|" + d.name) {
          case Some(last) -> {
            if last == ix and useAccepts(nameUse, d.kind) {
              acc.add(d)
            }
          }
          case None -> ()
        }
      }
    }
  }
  acc
}

func declsOfPackageNamed(tbl: in DeclTable, pkg: in String, name: in String): List[Decl] {
  val acc: List[Decl] = newList()
  for d in namedDecls(tbl, name, UseValue) {
    if d.pkg == pkg {
      acc.add(d)
    }
  }
  acc
}

// The cases of the union or enum with id `owner`.
func casesOf(tbl: in DeclTable, owner: in SymbolId): List[Decl] {
  val acc: List[Decl] = newList()
  for d in tbl.decls {
    match d.parent {
      case Some(pid) -> {
        if pid.id == owner.id and symKindIsCase(d.kind) {
          match mapGet(tbl.byId, toString(d.id.id)) {
            case Some(_) -> acc.add(d)
            case None -> ()
          }
        }
      }
      case None -> ()
    }
  }
  acc
}

func isPreludeName(name: in String): Bool {
  name == "Option" or name == "Result"
}

func inPrelude(tbl: in DeclTable, d: in Decl): Bool {
  if d.pkg != "Std.Core" {
    return false
  }
  if isPreludeName(d.name) {
    return true
  }
  match d.parent {
    case Some(pid) -> match declOfId(tbl, pid) { case Some(p) -> isPreludeName(p.name); case None -> false }
    case None -> false
  }
}

func bindingCovers(tbl: in DeclTable, b: in NameBinding, d: in Decl): Bool {
  if b.origName != d.name {
    return false
  }
  if d.pkg == b.pkg {
    return true
  }
  if reexportClosure(tbl, b.pkg).contains(d.pkg) {
    return true
  }
  for e in reexportedNames(tbl, b.pkg) {
    if e.name == d.name and e.pkg == d.pkg {
      return true
    }
  }
  false
}

// A candidate and how the file reaches it.
record Candidate {
  decl: Decl
  direct: Bool
  via: String
}

func addCandidate(acc: in List[Candidate], seen: in Map[String, Int], d: in Decl, direct: in Bool, via: in String): Unit {
  val key = toString(d.id.id)
  match mapGet(seen, key) {
    case Some(ix) -> {
      // A direct reach beats a re-export reach of the same declaration.
      if direct and not acc[ix].direct {
        acc[ix] = Candidate(decl = d, direct = true, via = via)
      }
    }
    case None -> {
      seen.add(key, acc.count)
      acc.add(Candidate(decl = d, direct = direct, via = via))
    }
  }
}

func joinQuoted(names: in List[String]): String {
  var s = ""
  var i = 0
  while i < names.count {
    if i > 0 {
      s = s + ", "
    }
    s = s + "'" + names[i] + "'"
    i = i + 1
  }
  s
}

func packagesOf(cands: in List[Candidate]): List[String] {
  val pkgs: List[String] = newList()
  for c in cands {
    if not pkgs.contains(c.decl.pkg) {
      pkgs.add(c.decl.pkg)
    }
  }
  pkgs
}

func unknownNameCode(nameUse: in NameUse): String {
  match nameUse {
    case UseType -> "T0010"
    case _ -> "T0020"
  }
}

func unknownNameMessage(nameUse: in NameUse, name: in String): String {
  match nameUse {
    case UseType -> "unknown type name '" + name + "'"
    case _ -> "unknown name '" + name + "'"
  }
}

// The declarations at one step, as a resolution: one package's overload set,
// one declaration, or T0123 when packages collide.
func resolveCandidates(cands: in List[Candidate], name: in String, how: in String): Resolution {
  val pkgs = packagesOf(cands)
  if pkgs.count > 1 {
    return RUnresolved(
      code = "T0123",
      message = "'" + name + "' is ambiguous: it is declared by " + joinQuoted(pkgs) + ", all " + how +
        " - qualify the reference (e.g. '" +
        pkgs[0] +
        "." +
        name +
        "')"
    )
  }
  val ids: List[SymbolId] = newList()
  var allFuncs = true
  for c in cands {
    ids.add(c.decl.id)
    if not symKindIsFunc(c.decl.kind) {
      allFuncs = false
    }
  }
  if allFuncs and ids.count > 1 {
    return ROverloads(ids = ids)
  }
  // One declaration, or a type and a function of one name in one package: the
  // newest registration (the checker's rule, kept until the differential
  // phase says otherwise).
  RSymbol(id = ids[ids.count - 1])
}

// The hint that says how to import a name a loaded package declares: the
// newest declaration of `name` in another package, `pub` or `internal` ones
// first.
func hiddenImportHint(tbl: in DeclTable, fsc: in FileScope, name: in String, nameUse: in NameUse): String {
  var pass = 0
  while pass < 2 {
    for d in reverseOf(namedDecls(tbl, name, nameUse)) {
      if d.pkg != fsc.pkg and d.pkg.length > 0 and (pass == 1 or declCrossPackageVisible(d)) {
        return importHintFor(tbl, fsc, d, name)
      }
    }
    pass = pass + 1
  }
  ""
}

func reverseOf(ds: in List[Decl]): List[Decl] {
  val acc: List[Decl] = newList()
  var i = ds.count - 1
  while i >= 0 {
    acc.add(ds[i])
    i = i - 1
  }
  acc
}

func parentNameOf(tbl: in DeclTable, d: in Decl): String {
  match d.parent {
    case Some(pid) -> match declOfId(tbl, pid) { case Some(p) -> p.name; case None -> "" }
    case None -> ""
  }
}

// The package a file imports to reach a kernel host package (`Std.XHost`
// behind `Std.X`): the public package when it is loaded and re-exports it.
func publicPackageOf(tbl: in DeclTable, pkg: in String): String {
  if not pkg.endsWith("Host") {
    return pkg
  }
  val home = pkg.substring(0, pkg.length - 4)
  match mapGet(tbl.packages, home) {
    case Some(info) -> if info.reexports.contains(pkg) { home } else { pkg }
    case None -> pkg
  }
}

func importHintFor(tbl: in DeclTable, fsc: in FileScope, d: in Decl, name: in String): String {
  val origin = d.pkg
  for alias in mapKeys(fsc.aliases) {
    if fsc.aliases[alias] == origin {
      return " (declared in " + origin + ", imported as " + alias + "; write " + alias + "." + name + ")"
    }
  }
  val parent = parentNameOf(tbl, d)
  val shown = if parent.length > 0 { parent } else { name }
  val home = publicPackageOf(tbl, origin)
  if home != origin {
    return " (declared in " + origin + "; add import " + home + ")"
  }
  " (declared in " + origin + "; add import " + origin + " or import " + origin + ".{" + shown + "})"
}

// The declarations at the step of §4.3 that decides a name, how the file
// reaches them, and the package-private ones a file could not use.
record Step {
  cands: List[Candidate]
  how: String
  hidden: List[Decl]
}

func stepOf(cands: in List[Candidate], how: in String, hidden: in List[Decl]): Step {
  Step(cands = cands, how = how, hidden = hidden)
}

// Steps 2-4 of §4.3: the first step that has a candidate.
func winningStep(tbl: in DeclTable, fsc: in FileScope, name: in String, nameUse: in NameUse): Step {
  // Step 2: the file's own package, any file.
  val own: List[Candidate] = newList()
  val ownSeen: Map[String, Int] = newMap()
  for d in namedDecls(tbl, name, nameUse) {
    if d.pkg == fsc.pkg {
      addCandidate(own, ownSeen, d, true, "")
    }
  }
  val hidden: List[Decl] = newList()
  if own.count > 0 {
    return stepOf(own, "declared by this package", hidden)
  }
  // Step 3: what the file imports.
  val reached: List[Candidate] = newList()
  val seen: Map[String, Int] = newMap()
  for d in namedDecls(tbl, name, nameUse) {
    if d.pkg != fsc.pkg and fsc.whole.containsKey(d.pkg) {
      val r = fsc.whole[d.pkg]
      val direct = match r { case ReachDirect(_) -> true; case ReachReexport(_) -> false }
      val via = match r { case ReachDirect(v) -> v; case ReachReexport(v) -> v }
      if declCrossPackageVisible(d) {
        addCandidate(reached, seen, d, direct, via)
      } else {
        hidden.add(d)
      }
    }
  }
  match mapGet(fsc.names, name) {
    case Some(bindings) -> {
      for b in bindings {
        if b.pkg == "extern" {
          val extId = internDefPath(tbl.interner, externTypeDefPath(b.origName))
          match declOfId(tbl, extId) {
            case Some(d) -> {
              if useAccepts(nameUse, d.kind) {
                addCandidate(reached, seen, d, true, b.via)
              }
            }
            case None -> ()
          }
        } else {
          for d in namedDecls(tbl, b.origName, nameUse) {
            if bindingCovers(tbl, b, d) {
              if declCrossPackageVisible(d) {
                addCandidate(reached, seen, d, not b.viaReexport, b.via)
              } else {
                hidden.add(d)
              }
            }
          }
        }
      }
    }
    case None -> ()
  }
  val direct: List[Candidate] = newList()
  val reexported: List[Candidate] = newList()
  for c in reached {
    if c.direct {
      direct.add(c)
    } else {
      reexported.add(c)
    }
  }
  if direct.count > 0 {
    return stepOf(direct, "imported by this file", hidden)
  }
  if reexported.count > 0 {
    return stepOf(reexported, "reached through this file's imports", hidden)
  }
  // Step 4: the prelude.
  val prelude: List[Candidate] = newList()
  val preludeSeen: Map[String, Int] = newMap()
  for d in namedDecls(tbl, name, nameUse) {
    if inPrelude(tbl, d) {
      addCandidate(prelude, preludeSeen, d, true, "")
    }
  }
  if prelude.count > 0 {
    return stepOf(prelude, "in the prelude", hidden)
  }
  stepOf(prelude, "", hidden)
}

/// Resolve the bare name `name`, written in the file `fsc` belongs to, at
/// steps 2-4 of §4.3.  The caller answers step 1 (locals) first.
pub func resolveBare(tbl: in DeclTable, fsc: in FileScope, name: in String, nameUse: in NameUse): Resolution {
  val step = winningStep(tbl, fsc, name, nameUse)
  if step.cands.count > 0 {
    return resolveCandidates(step.cands, name, step.how)
  }
  if step.hidden.count > 0 {
    return RUnresolved(
      code = "T0097",
      message = "'" + name + "' is package-private and cannot be referenced from another package " +
        "(mark it `pub` or `internal`)"
    )
  }
  RUnresolved(
    code = unknownNameCode(nameUse),
    message = unknownNameMessage(nameUse, name) + hiddenImportHint(tbl, fsc, name, nameUse)
  )
}

/// The package-private declaration of `name` that a file reaches through an
/// import but may not use, when nothing visible matches: the declaration whose
/// use is T0097.  The checker reports that at the use, so it needs the
/// declaration.
pub func hiddenDecl(tbl: in DeclTable, fsc: in FileScope, name: in String, nameUse: in NameUse): Option[Decl] {
  val step = winningStep(tbl, fsc, name, nameUse)
  if step.cands.count > 0 or step.hidden.count == 0 {
    None
  } else {
    Some(value = step.hidden[step.hidden.count - 1])
  }
}

/// The packages that collide on `name` in the file `fsc` belongs to: the
/// declaring packages of the step that decides it when it has candidates from
/// two or more packages (the T0123 case), else none.
pub func ambiguousPackages(tbl: in DeclTable, fsc: in FileScope, name: in String, nameUse: in NameUse): List[String] {
  val step = winningStep(tbl, fsc, name, nameUse)
  val pkgs = packagesOf(step.cands)
  if pkgs.count > 1 {
    pkgs
  } else {
    val none: List[String] = newList()
    none
  }
}

/// The packages declaring what `name` means in the file `fsc` belongs to: the
/// winning step's, so a function of any other package is shadowed or hidden.
pub func winningPackages(tbl: in DeclTable, fsc: in FileScope, name: in String, nameUse: in NameUse): List[String] {
  packagesOf(winningStep(tbl, fsc, name, nameUse).cands)
}

/// Every declaration named `name` that the file may reach bare, whatever the
/// tier it is reached at or its visibility: those of its own package, of the
/// packages it imports whole (and what they re-export), the names its selective
/// and `import extern` imports bind, and the prelude, in registration order.
/// Unlike `resolveBare` it does not pick: it is for a pass that must see every
/// reachable meaning of a name (the cases that share one, the arities of an
/// overload set a local function shadows).  It takes the file's scope, so it
/// is not an unfiltered lookup.
pub func visibleDecls(tbl: in DeclTable, fsc: in FileScope, name: in String, nameUse: in NameUse): List[Decl] {
  val acc: List[Decl] = newList()
  val seen: Map[String, Bool] = newMap()
  for d in namedDecls(tbl, name, nameUse) {
    if d.pkg == fsc.pkg or fsc.whole.containsKey(d.pkg) or inPrelude(tbl, d) {
      seen.add(toString(d.id.id), true)
      acc.add(d)
    }
  }
  match mapGet(fsc.names, name) {
    case Some(bindings) -> {
      for b in bindings {
        if b.pkg == "extern" {
          val extId = internDefPath(tbl.interner, externTypeDefPath(b.origName))
          match declOfId(tbl, extId) {
            case Some(d) -> if useAccepts(nameUse, d.kind) and not seen.containsKey(toString(d.id.id)) {
              seen.add(toString(d.id.id), true)
              acc.add(d)
            }
            case None -> ()
          }
        } else {
          for d in namedDecls(tbl, b.origName, nameUse) {
            if bindingCovers(tbl, b, d) and not seen.containsKey(toString(d.id.id)) {
              seen.add(toString(d.id.id), true)
              acc.add(d)
            }
          }
        }
      }
    }
    case None -> ()
  }
  acc
}

/// How the file `fsc` lets a declaration named `name` of package `origin` be
/// written bare: `Some("")` when no import is needed (the file's own package,
/// the prelude), `Some(import)` with the import as written that brings it in,
/// `None` when the file does not reach it.  For T0219: a name a file uses that
/// only a sibling file's import makes visible.
pub func bareVia(
  tbl: in DeclTable, fsc: in FileScope, name: in String, nameUse: in NameUse, origin: in String
): Option[String] {
  if origin == fsc.pkg {
    return Some(value = "")
  }
  for d in namedDecls(tbl, name, nameUse) {
    if d.pkg == origin and inPrelude(tbl, d) {
      return Some(value = "")
    }
  }
  match mapGet(fsc.whole, origin) {
    case Some(r) -> {
      return match r { case ReachDirect(v) -> Some(value = v); case ReachReexport(v) -> Some(value = v) }
    }
    case None -> ()
  }
  match mapGet(fsc.names, name) {
    case Some(bindings) -> {
      for b in bindings {
        if b.pkg != "extern" {
          for d in namedDecls(tbl, b.origName, nameUse) {
            if d.pkg == origin and bindingCovers(tbl, b, d) {
              return Some(value = b.via)
            }
          }
        }
      }
    }
    case None -> ()
  }
  None
}

/// The `import extern` that binds `name` in the file `fsc` belongs to, as
/// written, or `None`.
pub func externVia(fsc: in FileScope, name: in String): Option[String] {
  match mapGet(fsc.names, name) {
    case Some(bindings) -> {
      for b in bindings {
        if b.pkg == "extern" {
          return Some(value = b.via)
        }
      }
      None
    }
    case None -> None
  }
}

/// How the file `fsc` lets a qualified reference name the package `pkg`: an
/// import of it in any form (`Some(import)`), or `None`.
pub func qualifiedVia(fsc: in FileScope, pkg: in String): Option[String] {
  if pkg == fsc.pkg or pkg == "Std.Core" {
    return Some(value = "")
  }
  mapGet(fsc.directPkgs, pkg)
}

/// The text after a name's `unknown name` message that says how to import it,
/// with a leading space; "" when no loaded package declares the name.
pub func importHint(tbl: in DeclTable, fsc: in FileScope, name: in String, nameUse: in NameUse): String {
  hiddenImportHint(tbl, fsc, name, nameUse)
}

/// What a path resolved to and how many of its segments that used.  The rest
/// are members, left to the checker (§4.5).
pub record PathResolution {
  res: Resolution
  consumed: Int
}

// `name` as package `pkg` declares it, or re-exports it; a declaration of the
// package itself wins over a re-exported one (docs/01 §9.3).
func resolveInPackage(
  tbl: in DeclTable, fsc: in FileScope, pkg: in String, name: in String, nameUse: in NameUse
): Resolution {
  val pkgs: List[String] = newList()
  pkgs.add(pkg)
  for q in reexportClosure(tbl, pkg) {
    pkgs.add(q)
  }
  for e in reexportedNames(tbl, pkg) {
    if e.name == name and not pkgs.contains(e.pkg) {
      pkgs.add(e.pkg)
    }
  }
  for p in pkgs {
    val cands: List[Candidate] = newList()
    val seen: Map[String, Int] = newMap()
    var sawPrivate = false
    for d in namedDecls(tbl, name, nameUse) {
      if d.pkg == p {
        if p == fsc.pkg or declCrossPackageVisible(d) {
          addCandidate(cands, seen, d, true, "")
        } else {
          sawPrivate = true
        }
      }
    }
    if cands.count > 0 {
      return resolveCandidates(cands, name, "declared by " + p)
    }
    if sawPrivate {
      return RUnresolved(
        code = "T0097",
        message = "'" + name + "' is package-private and cannot be referenced from another package " +
          "(mark it `pub` or `internal`)"
      )
    }
  }
  RUnresolved(code = unknownNameCode(nameUse), message = unknownNameMessage(nameUse, pkg + "." + name))
}

func joinSegments(segs: in List[String], count: in Int): String {
  var s = ""
  var i = 0
  while i < count {
    if i > 0 {
      s = s + "."
    }
    s = s + segs[i]
    i = i + 1
  }
  s
}

// The package a leading run of `segs` names in this file: an alias, the file's
// own package, or the full path of a package the file imports in any form.
// Returns the segment count it used, or 0.
func leadingPackage(fsc: in FileScope, segs: in List[String]): Option[PackagePrefix] {
  var k = segs.count
  while k >= 1 {
    val text = joinSegments(segs, k)
    if k == 1 and fsc.aliases.containsKey(text) {
      return Some(value = PackagePrefix(pkg = fsc.aliases[text], count = k))
    }
    if text == fsc.pkg or fsc.directPkgs.containsKey(text) {
      return Some(value = PackagePrefix(pkg = text, count = k))
    }
    k = k - 1
  }
  None
}

record PackagePrefix {
  pkg: String
  count: Int
}

// The longest leading run of `segs` that names a loaded package the file does
// not import, for the "not imported" diagnostic.
func unimportedPackagePrefix(tbl: in DeclTable, segs: in List[String]): String {
  var k = segs.count
  while k >= 1 {
    val text = joinSegments(segs, k)
    if tbl.packages.containsKey(text) {
      return text
    }
    k = k - 1
  }
  ""
}

/// Resolve a dotted path `segs` written in the file `fsc` belongs to: a
/// qualified reference through a package the file names (an alias, the full
/// path of a package it imports, or its own package), or a bare name followed
/// by members.  A package the file does not import cannot be named, even when
/// an imported package imports it (§4.3).
pub func resolvePath(tbl: in DeclTable, fsc: in FileScope, segs: in List[String], nameUse: in NameUse): PathResolution {
  if segs.count == 0 {
    return PathResolution(res = RUnresolved(code = "T0020", message = "empty path"), consumed = 0)
  }
  match leadingPackage(fsc, segs) {
    case Some(prefix) -> {
      if prefix.count == segs.count {
        return PathResolution(res = RPackage(pkg = prefix.pkg), consumed = prefix.count)
      }
      val res = resolveInPackage(tbl, fsc, prefix.pkg, segs[prefix.count], nameUse)
      return PathResolution(res = res, consumed = prefix.count + 1)
    }
    case None -> ()
  }
  val first = resolveBare(tbl, fsc, segs[0], if segs.count == 1 { nameUse } else { UseValue })
  match first {
    case RUnresolved(_, _) -> {
      if segs.count > 1 {
        val unimported = unimportedPackagePrefix(tbl, segs)
        if unimported.length > 0 {
          return PathResolution(
            res = RUnresolved(
              code = unknownNameCode(nameUse),
              message = "unknown name '" + joinSegments(segs, segs.count) + "' (package " + unimported +
                " is not imported; add import " +
                unimported +
                ")"
            ),
            consumed = 0
          )
        }
      }
      PathResolution(res = first, consumed = 0)
    }
    case _ -> PathResolution(res = first, consumed = 1)
  }
}
