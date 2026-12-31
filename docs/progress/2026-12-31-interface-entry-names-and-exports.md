# Interface precondition entries: unambiguous names, exported natively

Follow-up to #10568 (#10393).

- The entry for an interface method is now `__lyric_ipre_<n>_<Interface>_<method>`, `<n>` being the interface name's
  length. The earlier `__` separator could split a name holding `_` in the wrong place, which silently dropped the
  caller-side check.
- The native backend exports these entries. A project that linked a dependency's separately compiled objects and
  called through its interface failed with an undefined reference.
- Tests: the skipped interface shapes, name round-trips, an objects-mode case and generic and `copy` construction
  sites.
