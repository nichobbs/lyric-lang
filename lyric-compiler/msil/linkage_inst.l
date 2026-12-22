//! msil/linkage_inst.l - the dotnet linkage rows of the layout-instance types a package emitted (docs/70 §9.5, D1544, D1553).
//!
//! A generic record or union at a layout-divergent argument is a class of its own (D1525, D1539, D1546), held by the package that
//! declares the generic.  After the package is emitted, this records one `IfLkInstance` row per instance (the CLR class, its fields or its
//! case classes) and one `IfLkFunc` row per member of the instance's `impl` blocks (the method of the package's `__TirInstances` class), so
//! a consumer finds the instances the package made by its interface: a restored layout-sensitive type used at a divergent argument with no
//! row is T0243.  Also sets the layout-sensitive bit on the declarations of the package's own layout-sensitive types.
package Msil.LinkageInst

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Symbols
import Lyric.Iface
import Lyric.IfaceBuild.{withLinkageBytes, withLayoutSensitiveBytes}
import Msil.Lowering

func linkTarget(): String {
  "dotnet"
}

/// A layout instance a package holds, as the bridge knows it: its instance key (`App::Box[uint]`), the package that holds its class, the
/// class's CLR FQN, and the DefPath keys of the members of the `impl` blocks that target it.
pub record MsilInstanceLinkIn {
  key: String
  home: String
  className: String
  memberKeys: List[String]
}

/// `s` with every character that is not a letter, digit or `_` replaced by `_`: the spelling of a key inside an emitted method's name.
pub func mangleKeyChars(s: in String): String {
  var res = ""
  var i = 0
  while i < s.length {
    val ch = s[i]
    if (ch >= 'a' and ch <= 'z') or (ch >= 'A' and ch <= 'Z') or (ch >= '0' and ch <= '9') or ch == '_' {
      res = res + toString(ch)
    } else {
      res = res + "_"
    }
    i = i + 1
  }
  res
}

func fieldShape(fields: in List[MField]): String {
  var s = ""
  for f in fields {
    s = s + f.name + ":" + msilTypeKey(f.fieldType) + ";"
  }
  s
}

func funcShape(f: in MFunc): String {
  var s = "("
  var k = 0
  while k < f.params.count {
    if k > 0 {
      s = s + ","
    }
    s = s + msilTypeKey(f.params[k])
    k = k + 1
  }
  s + ")" + msilTypeKey(f.ret)
}

/// The dotnet rows of `instances` held by `home`: the type row of each (owner the class FQN; shape its fields, or for a union the union
/// class then its case classes separated by `;`) and a function row for each member found in the package's `__TirInstances` class.
/// `items` are the package items the build emitted (the instances' classes and methods).  An instance whose class was not emitted gets no
/// row, so a consumer that needs it reports the gap.
pub func dotnetInstanceLinkEntries(
  home: in String, instances: in List[MsilInstanceLinkIn], items: in List[MPackageItem]
): List[IfLink] {
  val entries: List[IfLink] = newList()
  val hostClass = home + ".__TirInstances"
  val hostFuncs: List[MFunc] = newList()
  for item in items {
    match item {
      case MPFuncs(hc, funcs, _, _) -> if hc == hostClass { for f in funcs { hostFuncs.add(f) } }
      case _ -> ()
    }
  }
  for ins in instances {
    if ins.home != home {
      continue
    }
    var shape: Option[String] = None
    for item in items {
      match item {
        case MPRecord(rec) -> if rec.className == ins.className { shape = Some(value = fieldShape(rec.fields)) }
        case MPUnion(u) -> if u.baseName == ins.className {
          var s = ins.className + ";"
          for c in u.cases {
            s = s + c.name + ";"
          }
          shape = Some(value = s)
        }
        case _ -> ()
      }
    }
    match shape {
      case None -> ()
      case Some(sh) -> {
        entries.add(
          IfLink(
            key = ins.key,
            kind = IfLkInstance,
            owner = ins.className,
            name = "",
            shape = sh,
            flags = ifLinkInstance + ifLinkLayoutSensitive
          )
        )
        for mk in ins.memberKeys {
          val mangled = mangleKeyChars(mk)
          for f in hostFuncs {
            if isMemberMethodName(f.name, mangled) {
              entries.add(
                IfLink(
                  key = mk,
                  kind = IfLkFunc,
                  owner = hostClass,
                  name = f.name,
                  shape = funcShape(f),
                  flags = ifLinkInstance + ifLinkLayoutSensitive
                )
              )
            }
          }
        }
      }
    }
  }
  entries
}

/// `bytes`, the interface of package `pkg`, with the instance rows of the package added to its dotnet table (beside the function rows
/// already there) and the layout-sensitive bit set on `sensitiveKeys` (`Pkg::Name`) that are the package's own.  A format before 13 records
/// neither and comes back unchanged; an interface that cannot be read or rewritten comes back with the reason (I0012).
pub func withDotnetInstanceLinkage(
  bytes: in slice[Byte],
  pkg: in String,
  instances: in List[MsilInstanceLinkIn],
  sensitiveKeys: in List[String],
  items: in List[MPackageItem],
): LinkedInterface {
  val problems: List[LinkageProblem] = newList()
  val it = newDefPathInterner()
  match decodeIface(bytes, it) {
    case Ok(i) -> {
      if i.header.formatVersion < 13 {
        return LinkedInterface(bytes = bytes, problems = problems)
      }
      var cur = bytes
      val own: List[String] = newList()
      for k in sensitiveKeys {
        if Str.startsWith(k, pkg + "::") {
          own.add(k)
        }
      }
      if own.count > 0 {
        match withLayoutSensitiveBytes(cur, own) {
          case Ok(b) -> {
            cur = b
          }
          case Err(why) -> problems.add(instanceRowProblem(pkg, linkTarget(), "layout-sensitive marks", why))
        }
      }
      val extra = dotnetInstanceLinkEntries(pkg, instances, items)
      if extra.count == 0 {
        return LinkedInterface(bytes = cur, problems = problems)
      }
      val entries: List[IfLink] = newList()
      for t in i.linkage {
        if t.target == linkTarget() {
          for e in t.entries {
            entries.add(e)
          }
        }
      }
      for e in extra {
        entries.add(e)
      }
      val tables: List[IfLinkTable] = newList()
      tables.add(IfLinkTable(target = linkTarget(), entries = entries))
      match withLinkageBytes(cur, tables) {
        case Ok(b) -> LinkedInterface(bytes = b, problems = problems)
        case Err(why) -> {
          problems.add(instanceRowProblem(pkg, linkTarget(), "table of " + toString(extra.count) + " row(s)", why))
          LinkedInterface(bytes = cur, problems = problems)
        }
      }
    }
    case Err(why) -> {
      problems.add(instanceRowProblem(pkg, linkTarget(), "table", why))
      LinkedInterface(bytes = bytes, problems = problems)
    }
  }
}
