//! verifier_iface/iface_proven.l - which functions of a library are Proven, and what a consumer trusts
//! (docs/70 §10.3, D1187, D1188).
//!
//! `lyric build --prove` proves a library's functions and records `IfPProven(verifier, goalHash)` in its
//! package interface.  A function is Proven only when every goal of its own proof discharged and every
//! callee whose `ensures:` it assumes is itself Proven (at this verifier's version) or `@axiom`.  The goal
//! hash covers the function's own goals, those of the same-package functions it reaches, and the Proven
//! hash of each imported callee, so a callee that changes invalidates its callers.  A consumer trusts a
//! `Proven` only at the verifier version it was recorded by (`trustedProof`).
package Lyric.VerifierIface

import Std.Core
import Std.Collections
import Std.Hash as Hash
import Std.Encoding as Enc
import Std.String as Str
import Std.Sort as Sort
import Lyric.Iface

/// The version of the verifier a proof was made by.  It changes whenever the proof logic does: the
/// translation of a construct, a decision procedure, a hash input.  A `Proven` recorded at another
/// version is not trusted (D1188), so a compiler upgrade never reads an older proof as current.
pub val verifierVersion: String = "lyric-verifier/1"

/// `proof` as this compiler's verifier reads it: a `Proven` recorded by another version is not a proof.
pub func trustedProof(proof: in IfProof): IfProof {
  match proof {
    case IfPProven(v, _) -> if v == verifierVersion { proof } else { IfPNone }
    case _ -> proof
  }
}

/// Whether `proof` is a `Proven` recorded at another verifier version: what `lyric prove --explain` reports.
pub func proofIsStale(proof: in IfProof): Bool {
  match proof {
    case IfPProven(v, _) -> v != verifierVersion
    case _ -> false
  }
}

/// A function of the package whose goals all discharged under `lyric build --prove`, with the hash of those goals.
pub record DischargedFn {
  key: String
  goalHash: String
}

/// The proofs a `--prove` build holds for one package: the functions whose own goals discharged.  A package
/// built without `--prove` has none (`Option`), and records no verifier version.
pub record PackageProofs {
  discharged: List[DischargedFn]
}

/// What the interface builder needs to decide each function's `Proven` status (`resolveProven`): the package's
/// proofs, the callee keys each function's body reaches (`callsOfFunctions`), and what an imported callee earns.
pub record ProofInput {
  proofs: PackageProofs
  calls: Map[String, List[String]]
  imported: (String) -> Option[CalleeTrust]
}

/// A function of the package whose own goals all discharged: its DefPath key, the hash of its goals, and the
/// DefPath keys of the functions its body calls (of this package and of others).
pub record ProvenCandidate {
  key: String
  goalHash: String
  calls: List[String]
}

/// What a caller needs to know of a function of the package: whether its `ensures:` is assumed at a call
/// (a postcondition, or a contract the interface could not record completely) and whether it is `@axiom`.
pub record OwnFnInfo {
  assumesPost: Bool
  isAxiom: Bool
}

/// What a call to a function of another package lets the caller assume.
pub union CalleeTrust {
  /// The callee is `@axiom`, or Proven at this verifier's version, with this Proven hash ("" for an axiom).
  case CTTrusted(hash: String)
  /// The callee has no postcondition the caller assumes (or no interface is known): the call adds no
  /// assumption to be backed by a proof.
  case CTNothingAssumed
  /// The callee has a postcondition that is neither proven nor an axiom: its caller cannot be Proven.
  case CTUntrusted
}

/// The trust a call to the imported function declared by `d` earns.
pub func calleeTrustOfDecl(d: in IfDecl): CalleeTrust {
  match d.proof {
    case IfPAxiom -> return CTTrusted(hash = "")
    case _ -> ()
  }
  val assumes = match d.contracts {
    case Some(c) -> c.post.count > 0 or not c.postComplete
    case None -> true
  }
  if not assumes {
    return CTNothingAssumed
  }
  match d.level {
    case IfAxiom -> CTTrusted(hash = "")
    case _ -> match trustedProof(d.proof) {
      case IfPProven(_, h) -> CTTrusted(hash = h)
      case _ -> CTUntrusted
    }
  }
}

func sortedUnique(xs: in List[String]): List[String] {
  val seen: Map[String, Bool] = newMap()
  val out: List[String] = newList()
  for x in xs {
    if not seen.containsKey(x) {
      seen.add(x, true)
      out.add(x)
    }
  }
  val sorted = Sort.sort(out.toArray(), { a, b -> Str.compare(a, b) })
  val res: List[String] = newList()
  var i = 0
  while i < sorted.length {
    res.add(sorted[i])
    i = i + 1
  }
  res
}

/// The `Proven` status of each function of a package (by DefPath key), from the functions whose own goals
/// all discharged (`candidates`), what the package's functions are (`own`) and what an imported callee earns
/// (`imported`: None when no interface is known for the key).  A candidate is dropped, repeatedly, while it
/// calls a same-package function that assumes a postcondition and is neither `@axiom` nor still a candidate,
/// or an imported function whose trust is `CTUntrusted`; what remains is Proven, with the hash described in
/// the module header.
pub func resolveProven(
  candidates: in List[ProvenCandidate],
  own: in Map[String, OwnFnInfo],
  imported: in (String) -> Option[CalleeTrust],
): Map[String, IfProof] {
  val alive: Map[String, ProvenCandidate] = newMap()
  for c in candidates {
    if not alive.containsKey(c.key) {
      alive.add(c.key, c)
    }
  }
  var changed = true
  while changed {
    changed = false
    for k in mapKeys(alive) {
      val c = match mapGet(alive, k) { case Some(x) -> x; case None -> continue }
      var ok = true
      for callee in c.calls {
        match mapGet(own, callee) {
          case Some(info) -> {
            if info.assumesPost and not info.isAxiom and not alive.containsKey(callee) {
              ok = false
            }
          }
          case None -> match imported(callee) {
            case Some(t) -> match t {
              case CTUntrusted -> {
                ok = false
              }
              case _ -> ()
            }
            case None -> ()
          }
        }
      }
      if not ok {
        alive.remove(k)
        changed = true
      }
    }
  }
  val result: Map[String, IfProof] = newMap()
  for k in mapKeys(alive) {
    val c = match mapGet(alive, k) { case Some(x) -> x; case None -> continue }
    val material: List[String] = newList()
    val seen: Map[String, Bool] = newMap()
    val todo: List[String] = newList()
    todo.add(k)
    while todo.count > 0 {
      val cur = todo[todo.count - 1]
      todo.removeAt(todo.count - 1)
      if seen.containsKey(cur) {
        continue
      }
      seen.add(cur, true)
      match mapGet(alive, cur) {
        case Some(f) -> {
          material.add("goals " + f.goalHash)
          for callee in f.calls {
            if alive.containsKey(callee) {
              todo.add(callee)
            } else if not own.containsKey(callee) {
              match imported(callee) {
                case Some(t) -> match t {
                  case CTTrusted(h) -> material.add("callee " + callee + " " + h)
                  case _ -> ()
                }
                case None -> ()
              }
            }
          }
        }
        case None -> ()
      }
    }
    val digest = Str.toLower(Hash.sha256OfBytes(Enc.encodeUtf8(verifierVersion + "\n" + joinLines(sortedUnique(material)))))
    result.add(k, IfPProven(verifier = verifierVersion, goalHash = digest))
  }
  result
}

func joinLines(xs: in List[String]): String {
  var s = ""
  var i = 0
  while i < xs.count {
    if i > 0 {
      s = s + "\n"
    }
    s = s + xs[i]
    i = i + 1
  }
  s
}
