//! The union `b_logic.l` matches on, declared in another file of the package.  Its
//! `Double` payload keeps it outside what the verifier models (#10592).
package P

pub union Opt {
  case Has(v: Double)
  case Nothing
  case Other
}
