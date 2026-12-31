# `lyric test` warns about a test module nothing lists (#9068)

A `@test_module` under `tests/` that neither `[project.tests]` nor `[project.packages]` names was silently never run.
`lyric test` now warns W0045 for it, when the project has `[project.tests]` entries, and gives the line to add.
`lyric-stdlib`, whose tests CI runs file by file, declares no `[project.tests]` and is not affected.
