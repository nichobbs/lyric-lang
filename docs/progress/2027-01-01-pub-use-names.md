# `pub use P.{a, b}` re-exports those names (#8715 M9)

A selective `pub use` now re-exports the listed names to the packages that
import the facade, from source or from a built dependency, on every target
(D1686).
