# D1629: a function with no written result type is applied as `Unit`

Date: 2026-12-28
Refs: #10383, #8616 (docs/70 10.3)

A function declared without a result type returns `Unit`, so `lyric prove` applies its contract at a call
from another file of the package, as it does for a written `Unit` (D1609). This replaces D1609's last
sentence, which refused it (V0033).
