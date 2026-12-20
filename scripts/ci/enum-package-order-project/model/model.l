//! model.l - the package whose record has a field of another package's enum, in the fixture of `enum-package-order-e2e.sh` (#9069 item 1).
package EModel

import EKinds

pub record Entry {
  name: String
  kind: Kind
}

pub func mk(name: in String, k: in Kind): Entry {
  Entry(name = name, kind = k)
}
