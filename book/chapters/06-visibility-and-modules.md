# Visibility and Modules

In many languages, visibility is advisory. You put something in a `private` method and trust that other developers on your team won't work around it. In Java or C# the language gives you mechanisms, but also gives you `setAccessible(true)` and reflection as escape hatches. The discipline is cultural. Culture drifts.

Lyric's visibility system is structural. A package-private declaration is not accessible from outside its package — there is no workaround, no reflection escape hatch, no internal-but-not-really annotation. When you compile a package, the compiler emits only the public declarations into the contract artifact that other packages compile against. The private internals are not merely hidden; they are absent.

This chapter explains how Lyric's module system works, why it is organised around packages rather than files, and what happens at compilation boundaries.

## Packages and files

A package corresponds to a directory. Every `.l` file in the same directory belongs to the same package and carries a matching package declaration at the top:

```lyric
// account.l
package Account

// accountValidator.l (same directory)
package Account
```

Both files are part of the `Account` package. They can see each other's declarations as freely as if they were a single file. There is no `internal` keyword or `friend` mechanism — if you are in the same package, you have full access.

The compiler builds such a package from each file's own parse, so each file has to stand on its own:

- Every file parses by itself, and its errors are reported against that file's path and line.
- Every file declares the package its manifest entry names. A file that declares another package is `B0013`, even when it is the package's only file; a file with no `package` line is `P0020`. A file holding only comments adds nothing. (A single file you build on its own is named by its own `package` declaration.)
- An `import` of a package nothing provides for the target (a misspelling, a missing dependency) is `T0279` at that line.
- Imports belong to the file that writes them. A file sees the names its own imports bring in, plus every declaration of its package; an alias or a renamed import applies to its own file. If a file uses a name that only a sibling file imports, the build fails with `T0219`, naming the sibling and the import to copy:

  ```
  src/report.l: error[T0219] 12:15: 'joinList' is not imported by this file; only `import Std.String as Str` in src/format.l makes it visible, and a file's imports are its own: add `import Std.String as Str` to this file
  ```

  Two limits remain for now, because parts of the compiler still treat a package's imports as one set: a bare name two files import from different packages is ambiguous (`T0123`), and a renamed import whose new name another file's import also brings in is `T0148`. An alias two files bind to different packages (`import Std.Core as A` in one, `import Std.Math as A` in another) is fine: each file's `A` is its own.
- File-level annotations such as `@runtime_checked`, `@proof_required`, `@io` or `@test_module` describe the whole package. Write them on one file or on several; files that write them must agree. Two different verification levels, or one annotation written with different arguments, is `B0014`; `@pure` in one file and `@io` in another is `Y0009`. `@test_module`, `@bench_module` and `@contract_source` change how the whole package is compiled, so every file carries them or none does (`B0014`).
- `@cfg` is the exception: a file-level `@cfg` gates only its own file, for the build's features and target (`@cfg(target = "jvm")` keeps a file out of a dotnet build). A file it turns off adds no declarations or imports; its other file-level annotations still describe the package.
- A name declared in two files is a duplicate (`T0001`), reported against the second file.

Comments in a file's header stay comments. A `/* ... */` around old declarations keeps them out of the build, wherever its delimiters sit.

Sub-packages live in subdirectories. A file in `account/internal/` declares `package Account.Internal`. From the compiler's point of view `Account` and `Account.Internal` are separate packages with no special relationship to each other — the name hierarchy is a convention, not a visibility rule. If you want `Account.Internal` to be truly internal, simply don't re-export anything from it. In a project, each sub-package is its own `[project.packages]` entry (`"Account.Internal" = "src/account/internal"`), and the parent entry's directory leaves that subdirectory out. A subdirectory that is no entry of its own is just more files of the parent package, so they declare the parent's package.

File names are not meaningful to the compiler. You can name a file anything you like; what matters is the `package` declaration. `lyric fmt` enforces the convention that the file name matches the package name in lowercase, but the compiler itself doesn't care.

```lyric
// Any of these names would be fine for a file in the account/ directory:
package Account    // account.l, accountService.l, whatever.l — all valid
```

## The `pub` keyword

By default, every declaration is package-private: invisible outside the package. You make something public by adding `pub`:

```lyric
pub type AccountId = Long range 0 ..= MAX_ACCOUNT_ID    // visible outside
pub func openAccount(owner: in CustomerId): AccountId   // visible outside

func internalHelper(x: in Int): Int                     // package-private
```

`pub` applies to type declarations, functions, constants, interfaces, and union cases. For records, it applies at the field level too:

```lyric
pub record Customer {
  pub id: CustomerId          // visible
  pub email: Email            // visible
  internalNotes: String       // package-private
}
```

Here `Customer` is a public type, so callers outside the package can name the type and accept values of it. But `internalNotes` is package-private. Callers outside the package cannot read or write it, and more importantly, cannot construct a `Customer` using the default record constructor — the compiler rejects any construction expression that would require naming a private field.

This means a `pub` record with private fields needs a constructor function:

```lyric
pub func makeCustomer(id: in CustomerId, email: in Email): Customer {
  return Customer(
    id = id,
    email = email,
    internalNotes = ""
  )
}
```

Outside the `Account` package, callers use `makeCustomer`. Inside it, they can use the record syntax directly. This is Lyric's way of making smart constructors the default rather than a workaround.

The constructor must hang off something callers can name. A type-associated function such as `pub func Ledger.open(...)` on a package-private `Ledger` compiles, but from another package `Ledger.open(...)` is a visibility error (T0097) — the caller cannot name `Ledger`, and importing the package does not change that. Mark the type `pub` (or `internal`) if the function is meant to be called from outside.

The same rule holds wherever else you might name `Ledger` from outside its package: a type annotation (`val l: Other.Ledger`), a qualified pattern head matching one of its cases if `Ledger` were a union or enum instead, or — if `Ledger` were a record — a qualified record-pattern head (`case Other.Ledger { ... } -> ...`). Each is T0097, not T0020 — an `import` fixes "package not imported," never "type not visible."

The check does not need a qualifier to catch you, either. A package-private function can hand back a value of a private type without the caller ever naming it, and the first place the type is *named* is often the pattern that matches the value: `case Ledger { ... } -> ...` (bare, no `Other.` prefix) is still T0097, because the head names `Ledger` just as surely as a qualified head would. The same holds for a bare union/enum-case head (`case A -> ...`) matching a package-private case. A same-package private type, or a `pub` type from another package, never triggers this — only naming a genuinely private type from outside its package does, however the head is spelled.

A `pub` function cannot hand one out in the first place. What a `pub` (or `internal`) declaration exposes — its parameter and return types, a record's fields, a union's case payloads, an interface's method signatures, an alias's target — may name only types at least as visible as itself, including inside generic arguments such as `List[Ledger]`. A private alias in such a position is judged by what it stands for, since an alias is transparent: a private `alias Id = Int` is fine, a private alias of a private record is not. `pub func open(): Ledger` on a package-private `Ledger` is **T0212**: mark `Ledger` `pub`, or make `open` package-private. A method in `Ledger`'s own body, or a dot-named `pub func Ledger.open(...)`, reaches no further than `Ledger` and is checked as if it had `Ledger`'s visibility, so it is accepted.

Qualifying a package doesn't sidestep the import rule either. `Other.Ledger.open(...)` still needs `import Other` even though `Ledger` is spelled out in full — and the same goes for naming `Other.Ledger` in a type position, matching `Other.Kind.Case` in a union/enum pattern head, or matching `Other.Ledger { ... }` in a record-pattern head. Each is T0020 if `Other` isn't reachable from your file's own imports.

A record-pattern head must also actually name the record being matched: `case Blob { z = a } -> ...` against a `Ledger`-typed scrutinee is a compile error (T0137), the record-pattern counterpart of the union/enum case checks above — the head can never resolve to a different record (or to a union/enum case) than the value it is matched against.

::: sidebar
**Why not classes with access modifiers?** Class-based languages put visibility on each member and rely on developers to get it right per-field. Records in Lyric are structurally transparent by default inside their package and can be selectively exposed outside. The key difference is that the *construction* rule is automatic: if you expose a partial record, the compiler requires a constructor function without any extra annotation. You cannot accidentally expose a private field through direct construction.
:::

## Imports

Names from other packages are not in scope until you import them:

```lyric
import Money                           // the whole package
import Money.{Amount, Cents}           // named imports
import Std.Collections as Coll         // alias the entire package
```

Each form decides which names you can write bare:

- `import Money` brings every public name of `Money` into scope, along with the names of each package `Money` re-exports with `pub use` (the pattern the standard library's kernel modules use: `Std.Collections` re-exports `Std.CollectionsHost`, which declares `List`). What `Money` merely imports stays `Money`'s business: using one of those names is an error that names the package to import.
- `import Money.{Amount, Cents}` brings only `Amount` and `Cents`. Naming a union or enum type brings its cases too, so `case Square(n) ->` works after `import Shapes.{Shape}`. A listed name can be renamed: after `import Money.{Amount as Amt}` you write `Amt(cents = 5)` and `val a: Amt`, and `Amount` itself is not in scope. A local variable named `Amt` hides the rename only where the variable is in scope. Picking a name that something else already uses (your own declaration, another import, a package alias) is error T0148.
- `import Std.Collections as Coll` brings nothing bare; you write `Coll.newList()`.
  A package's qualified names include what it re-exports, so `Coll.newList()` works although `newList` lives in `Std.CollectionsHost`. Writing `Std.CollectionsHost.newList()` yourself needs `import Std.CollectionsHost` (T0020 otherwise).

Any package you import can also be named by its full path, `Money.Amount`, whatever the form. That includes constructors: `Money.Amount(cents = 100)` and, after `import Money as M`, `M.Amount(cents = 100)` build `Money`'s `Amount` even when your own package declares an `Amount` too, and a union case can be qualified by its union, `Shapes.Shape.Circle(r = 1)`. A dotted path always names a package, so `import Time.Instant` imports a package called `Time.Instant`; to pick `Instant` out of `Time`, write `import Time.{Instant}`.

The one exception is `Option` and `Result`: they come from `Std.Core` but are visible everywhere without an explicit import, together with `Some`, `None`, `Ok` and `Err`. Every other name needs an import. Spelling the package out does not get around this: `Std.Rest.RestClient.create(url)` in a file that does not import `Std.Rest` (directly or through a whole import) is a compile error pointing at the missing `import Std.Rest`. Using a name that exists but that your imports do not bring in is a compile error that says where the name lives and how to import it:

```
error[T0020]: unknown name 'trim' (declared in Std.String, imported as Str; write Str.trim)
```

There are no wildcard imports. `import Money.*` is a compile error. Every imported name must be written explicitly:

```lyric
// Good — every name is visible at a glance
import Account.{Account, AccountId, openAccount, closeAccount}

// Not valid — rejected by the compiler
import Account.*
```

Re-exports let a package surface names from its dependencies as part of its own public contract:

```lyric
pub use Money.Amount    // re-exports Amount as part of this package's surface
```

Callers of your package can then import `Amount` from you rather than having to know it originates in `Money`. This is useful for facade packages that present a unified surface over several implementation packages. `pub use Money` re-exports the whole package: it imports `Money` for your own code, and a file that imports your package whole sees `Money`'s names too, as does a selective import of one of them (`import Facade.{Amount}`).

The formatter enforces alphabetical ordering of import blocks. This is not just style: alphabetical ordering makes it possible to scan the import section and find a name in O(log n) with your eyes. When you are doing a refactoring and want to know where `Amount` is imported from, you look at the `A` section.

::: sidebar
**Why no wildcard imports?** Wildcard imports make it hard to trace where a name comes from — especially when two packages have types with similar names. In a codebase that uses explicit imports, one `grep` tells you which package `Amount` comes from. Lyric's formatter also enforces alphabetical import ordering, so import sections are scannable even in files with a dozen imports. This is a low-ceremony rule that pays for itself on the first refactoring.
:::

## Contract metadata

Every compiled Lyric package produces two artifacts:

- the assembly (or JAR) holding the compiled code
- inside it, one package interface per package: all `pub` signatures, contracts, type parameters, defaults and projection types

Downstream compilation uses the package interface, not the source. When you compile a package that imports `Money`, the compiler reads `Money`'s interface to learn what `Amount` is, what its constraints are, what functions operate on it, and what their contracts say. It never touches `money.l`.

This separation has a practical consequence: if you change a function body without changing its public signature or contracts, the interface does not change.

The package interface is also what powers `lyric public-api-diff`. Given the previous release's DLL and the new one, the tool compares their `pub` surfaces and reports whether any changes are breaking — additions are fine, removals are major, signature changes are major, contract narrowing is major. This runs in CI.

## Split-file mode

Most teams will author Lyric in the default unified mode: a single `.l` file per logical unit, with `pub` declarations and implementations together.

Teams that want Ada-style discipline can opt in to split files in `lyric.toml`:

```toml
[project]
file_layout = "split"
```

In split mode, you author each package as two files:

- `<package>.lspec` — `pub` declarations only (signatures, type aliases, interface definitions)
- `<package>.lbody` — implementations of the declared items

The semantics are identical to unified files. The compiler treats them as one package. The split is purely an authoring discipline: it enforces that every public function is declared before its body is written, which makes API review straightforward — reviewers can look at the `.lspec` diff to understand the API change without reading the implementation.

This mode is not for everyone. If your team does code review on unified files and has good tooling, the split adds ceremony without benefit. The option exists for teams migrating from Ada, or for safety-critical codebases where the API-first discipline is load-bearing.

## Stability annotations

On `pub` items, you can mark API stability:

```lyric
@stable(since="1.0")
pub func transfer(from: in AccountId, to: in AccountId, amount: in Amount): Result[Receipt, TransferError] {
  ...
}

@experimental
pub func bulkTransfer(transfers: in slice[TransferRequest]): Result[slice[Receipt], TransferError] {
  ...
}
```

`@stable(since="X.Y")` means the item's signature and semantics will not change in a breaking way from version `X.Y` onward — any removal or signature change is a SemVer major bump. `@experimental` means the item may change or disappear without a major version bump.

The compiler enforces one direction: a non-experimental `pub` function may not call `@experimental` items in the same package. This prevents stable APIs from accidentally depending on unstable ones. If you are stabilizing `transfer`, you must also stabilize everything it calls:

```lyric
@stable(since="1.0")
pub func transfer(...): Result[...] {
  bulkTransfer(...)    // compile error S0001: stable function calls experimental
}
```

The stability information is embedded in the package interface, so `lyric public-api-diff` can determine whether a change requires a major version bump without re-parsing source.

Unannotated `pub` items are treated as stable by the enforcement rules — omitting `@experimental` is not a license to break things.

## `@test_module` access

Test packages need access to package internals that are deliberately hidden from production consumers. Lyric provides a single mechanism for this:

```lyric
@test_module
package Account

test "internal helper handles edge case" {
  expect(internalHelper(0) == 0)    // can access package-private internalHelper
}
```

A package annotated `@test_module` can access non-`pub` declarations of the package it tests. It is the only mechanism for crossing the visibility boundary in tests. You cannot bypass it with a `pub` field that is only used in tests, or with a reflection call that the language would reject anyway.

The `@test_module` annotation is a signal to the compiler and to readers: this is test code; it has elevated access; it is not part of the production contract. Chapter 15 covers testing in full.

## Exercises

1. Create two packages in different directories: `Greet` (with a `pub func greet(name: in String): String`) and `Main` (that imports and calls it). Observe what happens if you remove `pub` from `greet`. What error does the compiler produce, and at which line?

2. Write a `pub record Product` with two `pub` fields (`name: String` and `priceCents: Int`) and one private field (`internalCode: String`). Try to construct it from outside the package using the record syntax. What error do you get? Now write a `pub func makeProduct(name: in String, priceCents: in Int): Product` inside the package that constructs it. Confirm the external caller compiles.

3. Try `import Std.*` (a wildcard import). What does the compiler say?

4. Add `@experimental` to a `pub` function, then call it from a `@stable(since="1.0")` function in the same package. What diagnostic does the compiler produce? Now remove `@stable` from the caller — does the error go away?

5. Create three packages: `Domain`, `Infrastructure`, and `App`. Have `Infrastructure` import from `Domain`, and `App` import from both. Try adding `import App.{SomeType}` to `Domain` — what happens? What does this tell you about circular dependencies?
