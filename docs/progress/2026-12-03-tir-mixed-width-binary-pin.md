# Mixed-width binary operators pinned in the TIR builder shapes (docs/70 phase 3c, D1031)

## What shipped

- `tir-builder-shapes-e2e.sh`: the `mixed_width_binary` fixture (`Int + Long`, `Long + Int`, `Long < Int`) builds, verifies and runs.
- #9078 was already fixed by `unifyPrimOperands`; this records the pin and closes the issue.
