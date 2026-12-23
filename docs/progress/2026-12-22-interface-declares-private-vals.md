# A package interface declares the private `val`s a consumer evaluates (#10319)

A carried default, generic body or generic contract may read the library's private `val`, or (from a default or contract)
call a private function. The consumer could not resolve either and the build failed with T0115.

- The producer declares each as a hidden declaration of the interface (no format change).
- The consumer declares a hidden `val` from the interface, without visibility and bound by its qualified name only, so user
  code cannot name it.
- The `val`'s field stays public and is marked: `[LyricHidden]` on MSIL, `ACC_SYNTHETIC` on the JVM.
- JVM: a specialised generic of another package can read that package's `val` (public ones failed too).

Pinned by `scripts/ci/carriable-interface-e2e.sh` and `scripts/ci/private-helper-carry-e2e.sh` (both targets, with the
reject cases).

The field marks interleave with the method marks in the MSIL `CustomAttribute` table, so the writer now sorts the rows by
parent, as ECMA-335 §II.22.10 requires (`Msil.CustomAttrOrderSelfTest`).
