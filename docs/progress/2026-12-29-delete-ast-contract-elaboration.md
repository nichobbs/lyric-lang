# 2026-12-29: the middle end stops rewriting bodies on the AST (docs/70 phase 3c)

`pipeCheckAndMono` no longer runs the AST contract elaborator or the body-only rewrites; native reachability reads the typed IR for what they added (D1596, #8613).
