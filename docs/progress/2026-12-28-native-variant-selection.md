# A native build selects a published variant (docs/76 N-P3, §8.3)

`lyric build` and `lyric test` for `--target native` now take the variant of a
published library whose settings are exactly the ones a source build would give
it: profile, release contracts, contracts and features. Declared variants are
selectable through `--features`; `B0077` names the settings when none matches.
Features or defines requested on a dependency entry are not implemented yet.
