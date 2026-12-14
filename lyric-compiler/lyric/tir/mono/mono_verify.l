//! mono_verify.l - Lyric.Tir.Mono: the check that every instance is a well formed function (docs/70 §7.2, D1388).
//!
//! The AST monomorphiser type-checked each specialisation again with its type arguments substituted and refused one whose
//! body did not check (M0007).  Here an instance is its generic's typed body with the arguments substituted, so the question
//! is whether the result is still well formed: the verifier (`Lyric.Tir.Verify`) runs on every instance the pass made, and a
//! failure is M0007 at the call that demanded the instance.  The source checker rejects every program whose generic body is
//! ill typed over its parameters, so this is a consistency check on the substitution, not a user-facing type error.
package Lyric.Tir.Mono

import Std.Core
import Std.Collections
import Std.String as Str
import Lyric.Lexer
import Lyric.Symbols
import Lyric.Tir
import Lyric.Tir.Build
import Lyric.Tir.Verify

/// The verifier failures of instances that the backends build correctly and that are known gaps of the entries the pass sees, each keyed on the
/// exact rule and the kind of instance and nothing else (every other rule still fires on such an instance, and these rules still fire on every
/// other instance): in an instance at a length (a value-generic opaque type's member), `field-exists` (an imported opaque type has no
/// fields in the consumer's entries, `ownOpaqueFields`, so the carried body's reads of its representation name no field, #10004).  An instance
/// of a generic carried from a restored package has no known gap now: `construct-arity` was one until a record's fields were read once
/// (D1401, #10003) and `assign-mutable` was another until #10004.
pub func isKnownVerifierGap(carried: in Bool, atLength: in Bool, rule: in String): Bool {
  atLength and rule == "field-exists"
}

/// The verifier's reason for the first failure of each instance in `inst` (the instances package), as M0007 diagnostics of `c`.
/// `others` are the output's other packages, whose declarations the instances may name.  An instance that calls a generic the
/// bundle has no declaration of (`c.tainted`) keeps its unmatched signature and is not judged, as `verifyMonoBundle` does.
func verifyInstances(c: in MCtx, inst: in TPackage, others: in List[PackageBuild]): Unit {
  if inst.funcs.count == 0 {
    return
  }
  val own: Map[Int, Bool] = newMap()
  for en in inst.symbols {
    own.add(en.sym.id, true)
  }
  val deps: List[TSymEntry] = newList()
  for pb in others {
    for en in pb.pkg.symbols {
      if not own.containsKey(en.sym.id) {
        own.add(en.sym.id, true)
        deps.add(en)
      }
    }
  }
  val reported: Map[Int, Bool] = newMap()
  for d in verifyPackage(inst, deps) {
    val name = match mapGet(c.outNames, d.fnSym.id) { case Some(k) -> k; case None -> "#" + toString(d.fnSym.id) }
    // The erased instances of the JVM policy (D1360) are at a member's own type parameters on purpose, so `closed-type` does not
    // apply to them (`isOwnParamInstanceDiag`, D1389).
    val atOwnParams = (c.erasedArgInstances or c.ownParamInstances) and isOwnParamInstanceDiag(c.outNames, d)
    // A bound call's callee signature still names the generic caller's own parameter, which the substitution of the instance does
    // not reach (#9981): a call whose expected type is open is not judged until the pass rewrites it.
    val openCallee = (d.rule == "call-arg-type" or d.rule == "call-result-type") and
      Str.contains(d.message, "expected param(")
    val knownGap = isKnownVerifierGap(
      c.carriedInsts.containsKey(d.fnSym.id),
      c.lengthInsts.containsKey(d.fnSym.id),
      d.rule
    )
    if not knownGap and not atOwnParams and not openCallee and not c.tainted.containsKey(d.fnSym.id) and not reported.containsKey(d.fnSym.id) {
      reported.add(d.fnSym.id, true)
      val message = "cannot specialise '" + name + "': with its type arguments substituted the body does not type-check (" +
        d.rule +
        ": " +
        d.message +
        "), so its operations on UInt/ULong, array or structured values cannot be lowered"
      match mapGet(c.demandSpans, d.fnSym.id) {
        case Some(sp) -> addDiagAt(c, "M0007", message, Some(value = d.fnSym), sp)
        case None -> addDiag(c, "M0007", message, Some(value = d.fnSym))
      }
    }
  }
}
