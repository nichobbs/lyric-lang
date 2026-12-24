//! iface_diff.l - the public-API difference of two package interfaces, what `lyric public-api-diff` reports
//! (docs/01 §13.5, D1565).
//!
//! A declaration is matched by its kind and name (not by its DefPath key, which carries the parameter types, so
//! a changed signature reads as one change and not as a removal and an addition).  Overloads of one name are
//! matched by signature first and then in declaration order.  Only `pub` declarations are part of the API.
package Lyric.Iface

import Std.Core
import Std.Collections
import Std.String as Str
import Std.Sort as Sort
import Lyric.Symbols
import Lyric.Tir

/// The first interface format that records a declaration's stability (D1573).
val stabilityFormat: Int = 16

/// One public declaration as the diff compares it.
record ApiEntry {
  label: String
  signature: String
  requiresTexts: List[String]
  ensuresTexts: List[String]
  isPure: Bool
  stability: String
  position: Int
}

/// The differences between the public surfaces of `oldI` and `newI`, two interfaces of one package, one line per
/// difference: the old declarations in source order, then the added ones.
///   - `  - <kind> <name>`                  a declaration was removed
///   - `  ~ <kind> <name>: <old> -> <new>`  its signature changed
///   - `  ~ <kind> <name>: <detail> [breaking]`  a contract clause changed in a breaking way (a `requires:`
///     clause added, an `ensures:` clause dropped), or the declaration lost `@pure`
///   - `  = <kind> <name>: <detail>`        a compatible contract change (a `requires:` clause dropped, an
///     `ensures:` clause added, gained `@pure`, or `@experimental` promoted to `@stable`)
///   - `  + <kind> <name>`                  a declaration was added
/// An entry about a declaration that was `@experimental` in the old interface carries `[experimental]` and is not
/// breaking (D040).
pub func diffIfaces(oldI: in Iface, oldIt: in DefPathInterner, newI: in Iface, newIt: in DefPathInterner): List[String] {
  val oldRecordsStability = oldI.header.formatVersion >= stabilityFormat
  val olds = apiEntries(oldI, oldIt)
  val news = apiEntries(newI, newIt)
  val matchOf: List[Int] = newList()
  val taken: List[Bool] = newList()
  for _ in news {
    taken.add(false)
  }
  // An unchanged overload is matched to itself before any other pairing, so a change to one overload is not reported
  // against another.
  for o in olds {
    var hit = -1
    var j = 0
    while j < news.count and hit < 0 {
      if not taken[j] and news[j].label == o.label and news[j].signature == o.signature {
        hit = j
      }
      j = j + 1
    }
    if hit >= 0 {
      taken[hit] = true
    }
    matchOf.add(hit)
  }
  var i = 0
  while i < olds.count {
    if matchOf[i] < 0 {
      var j = 0
      while j < news.count and matchOf[i] < 0 {
        if not taken[j] and news[j].label == olds[i].label {
          matchOf[i] = j
          taken[j] = true
        }
        j = j + 1
      }
    }
    i = i + 1
  }
  val result: List[String] = newList()
  var k = 0
  while k < olds.count {
    val o = olds[k]
    val tag = if o.stability == "experimental" { " [experimental]" } else { "" }
    if matchOf[k] < 0 {
      result.add("  - " + o.label + tag)
    } else {
      diffEntry(o, news[matchOf[k]], tag, oldRecordsStability, result)
    }
    k = k + 1
  }
  var n = 0
  while n < news.count {
    if not taken[n] {
      result.add("  + " + news[n].label)
    }
    n = n + 1
  }
  result
}

/// The note `lyric public-api-diff` prints when the old interface `oldI` of `label` predates stability (format
/// before 16, D1573): none of its declarations can be exempt as `@experimental`.
pub func baselineStabilityNote(oldI: in Iface, label: in String): Option[String] {
  if oldI.header.formatVersion >= stabilityFormat {
    return None
  }
  Some(
    value = "note: " + label + " was built with interface format " + toString(oldI.header.formatVersion) +
      ", which records no stability: all of its declarations are treated as stable"
  )
}

/// Whether any entry of `diffIfaces` breaks SemVer: a removal or signature change that is not `@experimental`, or a
/// contract clause changed in a breaking way.
pub func hasBreakingApiChanges(entries: in List[String]): Bool {
  var breaking = false
  for e in entries {
    val structural = (Str.startsWith(e, "  - ") or Str.startsWith(e, "  ~ ")) and not Str.contains(e, "[experimental]")
    if structural or Str.contains(e, "[breaking]") {
      breaking = true
    }
  }
  breaking
}

// `oldRecordsStability` false means the old declaration's stability is unknown, so a new annotation is not a change.
func diffEntry(
  o: in ApiEntry, n: in ApiEntry, tag: in String, oldRecordsStability: in Bool, result: in List[String]
): Unit {
  if o.signature != n.signature {
    result.add("  ~ " + o.label + ": " + o.signature + " -> " + n.signature + tag)
  }
  val breaking = if tag == "" { " [breaking]" } else { tag }
  for c in n.requiresTexts {
    if not o.requiresTexts.contains(c) {
      result.add("  ~ " + o.label + ": requires strengthened: " + c + breaking)
    }
  }
  for c in o.requiresTexts {
    if not n.requiresTexts.contains(c) {
      result.add("  = " + o.label + ": requires weakened: " + c)
    }
  }
  for c in o.ensuresTexts {
    if not n.ensuresTexts.contains(c) {
      result.add("  ~ " + o.label + ": ensures weakened: " + c + breaking)
    }
  }
  for c in n.ensuresTexts {
    if not o.ensuresTexts.contains(c) {
      result.add("  = " + o.label + ": ensures strengthened: " + c)
    }
  }
  if o.isPure and not n.isPure {
    result.add("  ~ " + o.label + ": no longer @pure" + breaking)
  }
  if not o.isPure and n.isPure {
    result.add("  = " + o.label + ": now @pure")
  }
  if oldRecordsStability and o.stability != "experimental" and n.stability == "experimental" {
    result.add("  ~ " + o.label + ": stable -> experimental")
  }
  if o.stability == "experimental" and n.stability != "experimental" {
    result.add("  = " + o.label + ": experimental -> " + n.stability)
  }
}

// The public declarations of `i`, in source order.  An interface too old to record positions (all zeros) sorts by
// label instead, which is deterministic but not the source order.
func apiEntries(i: in Iface, it: in DefPathInterner): List[ApiEntry] {
  val entries: List[ApiEntry] = newList()
  for d in i.decls {
    match d.vis {
      case IfPublic -> entries.add(apiEntry(it, d))
      case _ -> ()
    }
  }
  val sorted = Sort.sort(
    entries.toArray(),
    { a, b ->
      if a.position != b.position {
        if a.position < b.position {
          -1
        } else {
          1
        }
      } else {
        Str.compare(a.label, b.label)
      }
    }
  )
  val res: List[ApiEntry] = newList()
  for e in sorted {
    res.add(e)
  }
  res
}

func apiEntry(it: in DefPathInterner, d: in IfDecl): ApiEntry {
  val requiresTexts: List[String] = newList()
  val ensuresTexts: List[String] = newList()
  match d.contracts {
    case Some(c) -> {
      for cl in c.pre {
        requiresTexts.add(cl.text)
      }
      for cl in c.post {
        ensuresTexts.add(cl.text)
      }
    }
    case None -> ()
  }
  val isPure = match d.detail { case IfDFunc(_, _, _, _, _, p, _) -> p; case _ -> false }
  ApiEntry(
    label = ifKindName(d.kind) + " " + apiName(d),
    signature = apiSignature(it, d),
    requiresTexts = requiresTexts,
    ensuresTexts = ensuresTexts,
    isPure = isPure,
    stability = d.attrs.stability,
    position = d.attrs.position
  )
}

// The declaration's name inside its package, without the parameter types a DefPath segment carries (an `impl`'s
// segment names its interface in the same place, so it is kept).
func apiName(d: in IfDecl): String {
  var name = ""
  for seg in d.path.segments {
    var s = seg
    if not Str.startsWith(seg, "$impl") {
      match Str.indexOf(seg, "(") {
        case Some(at) -> {
          s = seg.substring(0, at)
        }
        case None -> ()
      }
    }
    name = if name.length == 0 { s } else { name + "." + s }
  }
  name
}

// What a consumer can see of `d` beyond its name, on one line.
func apiSignature(it: in DefPathInterner, d: in IfDecl): String {
  var prefix = ""
  if d.attrs.isIo {
    prefix = prefix + "@io "
  }
  if d.attrs.isRef {
    prefix = prefix + "ref "
  }
  if d.attrs.isForeign {
    prefix = prefix + "foreign "
  }
  if d.attrs.sendable {
    prefix = prefix + "@sendable "
  }
  if d.attrs.isEntry {
    prefix = prefix + "entry "
  }
  if d.attrs.derives.count > 0 {
    prefix = prefix + "@derive(" + joinList(d.attrs.derives, ", ") + ") "
  }
  val body = match d.detail {
    // A template's file and line are not part of its surface.
    case IfDTemplate(source, _, _, _, _) -> source
    // `@pure` is reported as its own change (gaining it is compatible), not as a different signature.
    case IfDFunc(tps, ps, ret, isAsync, isAxiom, _, isGenerator) -> detailText(
      it,
      IfDFunc(
        typeParams = tps,
        params = ps,
        ret = ret,
        isAsync = isAsync,
        isAxiom = isAxiom,
        isPure = false,
        isGenerator = isGenerator
      )
    )
    case _ -> detailText(it, d.detail)
  }
  oneLine(prefix + apiName(d) + body)
}

func oneLine(s: in String): String {
  var res = ""
  for part in Str.split(s, "\n") {
    val t = Str.trim(part)
    if t.length > 0 {
      res = if res.length == 0 { t } else { res + " " + t }
    }
  }
  res
}
