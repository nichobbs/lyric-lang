# The open-binding tables are keyed by node (#8613)

Follow-up to D1709 (docs/70 phase 3b, D1710). The ten checker tables that settle
open type arguments, and the keys that link them, are `NodeId`s instead of
source-span strings. No user-visible behaviour changes.
