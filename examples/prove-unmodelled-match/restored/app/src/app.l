//! `HttpError` here is the dependency's, restored as a compiled assembly.
//! The standard library's union of that name says nothing about it, and the
//! dependency's has a `Double` payload, which the verifier does not model.
//! So the arms are not modelled and the postcondition (false for `Zop`) is
//! not proved (#8230).
@proof_required
package App

import Mylib.{HttpError}

pub func f(e: in HttpError): Bool
  ensures: result
{
  match e {
    case Zap(_) -> true
    case Zop -> false
  }
}
