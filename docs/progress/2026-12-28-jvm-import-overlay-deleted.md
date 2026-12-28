# The JVM codegen no longer reads an import-aware registry (docs/70 phase 4b, #8895)

The unread by-reference callee index and the codegen's import overlay are deleted (D1613). The reachability walk still uses the overlay.
