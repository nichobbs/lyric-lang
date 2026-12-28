# Publishing declared native variants (docs/76 N-P3, §8.3)

`lyric.toml` takes `[native.variants.<name>]` tables (`features`,
`default_features`, `define`, `profile`, `release_contracts`, `contracts`).
`lyric publish` builds each beside the implicit `debug` and `release` variants,
at most 8 in all, and the satellite index records their settings. A consumer
build does not yet select a declared variant.
