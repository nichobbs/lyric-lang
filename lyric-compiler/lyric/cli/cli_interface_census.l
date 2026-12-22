package Lyric.Cli

import Std.Core
import Std.Collections
import Std.Console as Console
import Std.String as Str
import Lyric.Parser
import Lyric.Symbols
import Lyric.Iface
import Lyric.IfaceItems
import Lyric.ContractMeta as Meta
import Lyric.RestoredPackages as Restored

// ─────────────────────────────────────────────────────────────────────────────
// `lyric interface census <assembly.dll|library.jar>` (docs/70 phase 5b)
// ─────────────────────────────────────────────────────────────────────────────
// For each package the library embeds, compares the declarations a consumer reads from the
// contract metadata (the parse of the synthesised source) with the ones `Lyric.IfaceItems`
// builds from the package interface, one line of normal-form text per declaration
// (`Lyric.IfaceItems.itemShapes`), and counts the differences.  A package whose two sets are
// equal can be consumed from its interface.  `--verbose` lists each differing line.
// Exit 0 when every package matches, 1 when any differs or the library cannot be read.
func censusUsage(): Int {
  printErr("usage: lyric interface census [--verbose] [--with <library>]... <assembly.dll|library.jar>")
  1
}

func shapeSet(shapes: in List[String]): Map[String, Bool] {
  val m: Map[String, Bool] = newMap()
  for s in shapes {
    m.add(s, true)
  }
  m
}

func contractEntriesOf(path: in String): List[Meta.ContractEntry] {
  if Str.endsWith(path, ".jar") {
    Meta.readAllContractsFromJarFile(path)
  } else {
    Meta.readAllContractsFromFile(path)
  }
}

pub record CensusLine {
  pkg: String
  contractCount: Int
  ifaceCount: Int
  same: Int
  onlyContract: List[String]
  onlyIface: List[String]
  additions: List[String]
  notes: List[String]
}

func isIdentChar(ch: in String): Bool {
  (ch >= "a" and ch <= "z") or (ch >= "A" and ch <= "Z") or (ch >= "0" and ch <= "9") or ch == "_"
}

// One host type may be declared under several names in a package (`extern type Instant =
// System.DateTime` and `extern type FileTime = System.DateTime`); a type of the interface says only
// the host, so the item builder picks one of the names.  Every name denotes the same type, so the
// comparison renames each alias of a host to the smallest of them.
pub func externAliases(shapes: in List[String]): Map[String, String] {
  val byHost: Map[String, String] = newMap()
  val named: List[List[String]] = newList()
  for s in shapes {
    if Str.startsWith(s, "extern type ") {
      val rest = s.substring(12, s.length - 12)
      match Str.indexOf(rest, " = ") {
        case Some(eq) -> {
          var name = rest.substring(0, eq)
          match Str.indexOf(name, "[") {
            case Some(b) -> {
              name = name.substring(0, b)
            }
            case None -> ()
          }
          val host = rest.substring(eq + 3, rest.length - eq - 3)
          val pair: List[String] = newList()
          pair.add(name)
          pair.add(host)
          named.add(pair)
          match mapGet(byHost, host) {
            case Some(cur) -> if name < cur { byHost.add(host, name) }
            case None -> byHost.add(host, name)
          }
        }
        case None -> ()
      }
    }
  }
  val res: Map[String, String] = newMap()
  for p in named {
    match mapGet(byHost, p[1]) {
      case Some(canon) -> if canon != p[0] { res.add(p[0], canon) }
      case None -> ()
    }
  }
  res
}

pub func renameAliases(shape: in String, aliases: in Map[String, String]): String {
  var res = ""
  var run = ""
  var i = 0
  while i < shape.length {
    val ch = shape.substring(i, 1)
    if isIdentChar(ch) {
      run = run + ch
    } else {
      res = res + (match mapGet(aliases, run) { case Some(a) -> a; case None -> run }) + ch
      run = ""
    }
    i = i + 1
  }
  res + (match mapGet(aliases, run) { case Some(a) -> a; case None -> run })
}

func canonShapes(shapes: in List[String], aliases: in Map[String, String]): List[String] {
  val res: List[String] = newList()
  for s in shapes {
    res.add(renameAliases(s, aliases))
  }
  res
}

pub func censusOf(
  contractShapes0: in List[String],
  ifaceShapes0: in List[String],
  externLines: in List[String],
  pkg: in String,
  notes: in List[String],
): CensusLine {
  val all: List[String] = newList()
  for s in externLines {
    all.add(s)
  }
  for s in contractShapes0 {
    all.add(s)
  }
  for s in ifaceShapes0 {
    all.add(s)
  }
  val aliases = externAliases(all)
  val contractShapes = canonShapes(contractShapes0, aliases)
  val ifaceShapes = canonShapes(ifaceShapes0, aliases)
  val a = shapeSet(contractShapes)
  val b = shapeSet(ifaceShapes)
  val onlyA: List[String] = newList()
  val onlyB: List[String] = newList()
  var same = 0
  for s in contractShapes {
    if b.containsKey(s) {
      same = same + 1
    } else {
      onlyA.add(s)
    }
  }
  val added: List[String] = newList()
  for s in ifaceShapes {
    if not a.containsKey(s) {
      if isAddition(s) {
        added.add(s)
      } else {
        onlyB.add(s)
      }
    }
  }
  CensusLine(
    pkg = pkg,
    contractCount = contractShapes.count,
    ifaceCount = ifaceShapes.count,
    same = same,
    onlyContract = onlyA,
    onlyIface = onlyB,
    additions = added,
    notes = notes
  )
}

// A default's thunk is a function of the contract's source (`Lyric.ContractElaborator`'s
// `__lyric_default__...`); the interface carries the default itself as typed TIR (D482), so a
// thunk has no declaration to compare.
func isDefaultThunk(shape: in String): Bool {
  Str.contains(shape, "func __lyric_default__")
}

// `@pure` and `@io` are left out of the comparison on both sides.  A package declared `@pure` has every
// function pure (the contract records that once on the package, the interface on each function),
// and the contract of a function that also carries `@stable` lost its `@pure` or `@io`; the interface
// has it, which is the more accurate answer, so it is never a difference.
func withoutPure(shape: in String): String {
  Str.replace(Str.replace(shape, "@pure ", ""), "@io ", "")
}

// A public value or constant, or an `internal` function, only the interface lists: the contract
// leaves out a `val` it cannot inline and `internal` items of its own package.  The checker
// seeing them is correct, so they are counted apart from the differences.
func isAddition(shape: in String): Bool {
  Str.startsWith(shape, "pub val ") or Str.startsWith(shape, "pub const ") or Str.startsWith(shape, "internal ")
}

func contractShapesOf(c: in Meta.Contract): List[String] {
  val src = Restored.synthesiseSource(c, newList())
  val res: List[String] = newList()
  for s in itemShapes(parse(src).file.items) {
    if not isDefaultThunk(s) {
      res.add(withoutPure(s))
    }
  }
  res
}

func ifaceShapesOf(items: in List[Item]): List[String] {
  val res: List[String] = newList()
  for s in itemShapes(items) {
    res.add(withoutPure(s))
  }
  res
}

func cmdInterfaceCensus(argv: in slice[String]): Int {
  var verbose = false
  val withLibs: List[String] = newList()
  var path = ""
  var i = 2
  while i < argv.length {
    if argv[i] == "--verbose" {
      verbose = true
    } else if argv[i] == "--with" and i + 1 < argv.length {
      withLibs.add(argv[i + 1])
      i = i + 1
    } else if path.length == 0 {
      path = argv[i]
    } else {
      return censusUsage()
    }
    i = i + 1
  }
  if path.length == 0 {
    return censusUsage()
  }
  match interfacesOf(path) {
    case None -> 1
    case Some(found) -> {
      // The extern types the library may name are declared by it or by a library it builds on.
      val externNames: Map[String, String] = newMap()
      val externLines: List[String] = newList()
      val named: List[FoundIface] = newList()
      for f0 in found {
        named.add(f0)
      }
      for lib in withLibs {
        match interfacesOf(lib) {
          case Some(more) -> {
            for f1 in more {
              named.add(f1)
            }
          }
          case None -> return 1
        }
      }
      for entry in named {
        match decodeIface(entry.bytes, newDefPathInterner()) {
          case Ok(iface) -> {
            externNamesOf(iface, externNames)
            for d in iface.decls {
              match d.detail {
                case IfDExtern(_, host) -> if d.attrs.declName.length > 0 {
                  externLines.add("extern type " + d.attrs.declName + " = " + host)
                }
                case _ -> ()
              }
            }
          }
          case Err(_) -> ()
        }
      }
      val contracts: Map[String, Meta.Contract] = newMap()
      for e in contractEntriesOf(path) {
        match Meta.parseFromJson(e.json) {
          case Some(c) -> contracts.add(c.packageName, c)
          case None -> ()
        }
      }
      var status = 0
      var packages = 0
      var matching = 0
      var onlyContract = 0
      var genericFns = 0
      var carriedBodies = 0
      var onlyIface = 0
      var readable = 0
      for entry in found {
        val interner = newDefPathInterner()
        match decodeIface(entry.bytes, interner) {
          case Err(msg) -> {
            printErr("interface census: " + path + " (" + entry.label + "): " + msg)
            status = 1
          }
          case Ok(iface) -> match mapGet(contracts, iface.header.pkg) {
            case None -> {
              Console.println(iface.header.pkg + ": no contract metadata to compare with")
              status = 1
            }
            case Some(contract) -> {
              val built = itemsOfIface(iface, interner, externNames)
              for d in iface.decls {
                match d.detail {
                  case IfDFunc(tps, _, _, _, _, _, _) -> if tps.count > 0 and ifKindCode(d.kind) == ifKindCode(IfKFunc) {
                    genericFns = genericFns + 1
                    match d.body {
                      case Some(_) -> {
                        carriedBodies = carriedBodies + 1
                      }
                      case None -> if verbose { Console.println("  ? no body: " + defPathKey(d.path)) }
                    }
                  }
                  case _ -> ()
                }
              }
              val line = censusOf(
                contractShapesOf(contract),
                ifaceShapesOf(built.items),
                externLines,
                iface.header.pkg,
                built.notes
              )
              packages = packages + 1
              if defaultsCarried(iface) and keysUnique(iface) {
                readable = readable + 1
              } else {
                Console.println(
                  iface.header.pkg +
                    ": a default is not carried or two declarations share a key, so a consumer reads this package from its contract metadata"
                )
              }
              onlyContract = onlyContract + line.onlyContract.count
              onlyIface = onlyIface + line.onlyIface.count
              val differs = line.onlyContract.count + line.onlyIface.count + line.notes.count
              if differs == 0 {
                matching = matching + 1
              } else {
                status = 1
              }
              Console.println(
                line.pkg + ": " + toString(line.same) + " of " + toString(line.contractCount) + " contract declarations match, " +
                  toString(line.onlyContract.count) +
                  " only in the contract, " +
                  toString(line.onlyIface.count) +
                  " only in the interface, " +
                  toString(line.notes.count) +
                  " inexpressible, " +
                  toString(line.additions.count) +
                  " additions"
              )
              if verbose {
                for s in line.onlyContract {
                  Console.println("  - " + s)
                }
                for s in line.additions {
                  Console.println("  ~ " + s)
                }
                for s in line.onlyIface {
                  Console.println("  + " + s)
                }
                for s in line.notes {
                  Console.println("  ! " + s)
                }
              }
            }
          }
        }
      }
      Console.println(
        "census: " + toString(matching) + " of " + toString(packages) + " packages match, " + toString(carriedBodies) +
          " of " +
          toString(genericFns) +
          " exported generic functions carry a body (" +
          toString(onlyContract) +
          " declarations only in the contract, " +
          toString(onlyIface) +
          " only in the interface); " +
          toString(readable) +
          " of " +
          toString(packages) +
          " packages are read from their interface by a consumer's checker"
      )
      status
    }
  }
}
