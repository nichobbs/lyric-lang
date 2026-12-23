# A consumer reads the interfaces the 0.7.16 seed wrote (#10332)

A library built by the seed and a consumer built by `main` failed with I0002 "a default argument declared in another
package" when a call left out a default that was not a literal, such as a record field `= newList()`.

The seed writes interface format 7 and the reader's minimum was 8 (D1180 took the seed to write 8), so the whole
interface was discarded, carried defaults included. The minimum is now 7. The only difference between 7 and 8 is the
`isGenerator` flag (D1038), which is read and written from format 8.

Pinned in `iface_self_test.l` by the bytes the seed wrote.

A format-7 file does not say whether an `async` function is a generator, so a format-7 default that names one is read as
not carried (D1567, which also records that reading format 7 lapses with D1565 slice 5).

A default the interface of a restored package does not supply is I0017, not I0002, also for a package read from its
contract source.

`scripts/ci/seed-built-dependency-e2e.sh` builds the libraries with the seed itself.
