# Generic host instantiations as declared extern types (#10541 step 2)

A member whose result is a generic host type (`ProcessStartInfo.Environment`) is
typed as the `extern type` that names it, spelled with the instantiation in
brackets or open. Instance members of a bracketed alias now build, and an
instance member of a generic interface's generic base interface
(`IDictionary<K, V>.Count`, declared on `ICollection<KeyValuePair<K, V>>`)
resolves.
