# MSIL typed-IR lowering: generic instances are placed from the hoisted package (docs/70 phase 4c part 23, D1417)

The instances a package's generics produce were placed into its class from the monomorphiser's result, so they missed the await/return hoist and fell back when a `?`, `await` or early `return` sat in an operand after another operand. They are now placed from the hoisted package; `hoisted_literal_shape_self_test.l` builds and passes under strict mode. Tracked in #10043 and #10044.
