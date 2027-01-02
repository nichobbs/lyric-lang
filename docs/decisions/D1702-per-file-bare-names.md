# D1702 - a bare name means what its file imports (#8690)

**Status:** shipped.  Supersedes the two restrictions D300 kept.

## Context

D300 made imports per file but kept two restrictions while later passes read the
union of a package's imports: a bare name two files import from different
packages was `T0123`, and a rename whose new name a sibling's import brought in
was `T0148`.  The backends now lower from the checker's resolved symbol and the
alias rewriter is gone (D1689), so nothing reads the union's names.

## Decision

Both restrictions are removed.  Where a name is written, the writing file's
imports decide it: its ambiguity check, and which functions it may call bare,
look at that file alone when its imports reach a declaration of the name.  A
file whose imports reach none still resolves through a sibling's, so the use is
reported as `T0219` naming the import to add.  A synthesised declaration, which
has no file, is still judged by the union.
