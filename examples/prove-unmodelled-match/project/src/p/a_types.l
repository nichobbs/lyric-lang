//! The union `b_logic.l` matches on, declared in another file of the package.  Its
//! `Float` payload keeps it outside what the verifier models (#10592).
package P

pub union Opt {
  case Has(v: Float)
  case Nothing
  case Other
}
