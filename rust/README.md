# Midas in Rust

The Rust rewrite of the portal (`tools/portal.py` + `tools/portal.html`) as a native Windows app.
The plan: **Tauri** for the window (it reuses `portal.html`), **SQLite** (`rusqlite`) for scan
history, and a shared core library. The Python portal is the reference: the Rust code must give
the same search results and market values.

```
rust/
├── Cargo.toml          the workspace: lists the crates below
└── midas-core/         library: price logic, (soon) loading Midas.lua, query language
    ├── Cargo.toml
    └── src/
        ├── lib.rs      the crate root: declares the modules
        └── prices.rs   market value, trend, AH labels + their tests
```
Coming next: `midas-cli` (a `midas search "mv>10g"` command), then the Tauri app.

## Commands (run from this `rust/` folder)
```powershell
cargo test                               # build and run every test
cargo test trend                         # only tests whose name contains "trend"
cargo clippy --all-targets -- -D warnings  # the linter: catches common mistakes and style issues
cargo fmt                                # format all code the standard way
cargo doc --open                         # build the docs from the /// comments and open them
```
The build output goes into `rust/target/` (ignored by git).

## Lessons
Each PR adds one lesson here. The code itself has comments explaining each new idea where it first
appears, so read the source alongside these notes.

### Lesson 1: crates, functions, `Option`, borrowing (PR: core price functions)
Read `midas-core/src/prices.rs` from top to bottom. The new ideas, in the order they appear:

- **Crate, package, workspace.** A *crate* is one library or program. `Cargo.toml` describes it (name,
  dependencies). A *workspace* groups several crates that build together, which is how the CLI and the
  app will share `midas-core`.
- **Modules.** `pub mod prices;` in `lib.rs` pulls in `prices.rs`. Everything is private unless marked `pub`.
- **Types are explicit at the edges.** Function arguments and return types must be written out
  (`fn median(values: &[f64]) -> Option<f64>`). Inside a function Rust usually infers them (`let n = ...`).
- **`Option<T>` instead of null.** A value that might be missing is `Some(x)` or `None`, and the
  compiler won't let you use it as a plain number until you handle the `None` case. `?` is the shortcut
  "if this is `None`, return `None` right now."
- **Ownership and borrowing**, the idea that makes Rust different. Every value has one *owner*, and it is
  freed when the owner goes away (no garbage collector). `&[f64]` and `&str` are *borrows*: read-only
  views of data someone else owns. `median` borrows the samples, so it has to copy them (`to_vec()`) before
  sorting, because sorting would change data it doesn't own.
- **`let` vs `let mut`.** Variables can't change unless declared `mut`.
- **Iterators and closures.** `samples.iter().filter(|&x| ...).collect()` is the Rust version of a Python
  list comprehension. `|x| ...` is a closure (like a Python `lambda`).
- **Lifetimes** (just a first look). `ah_label` returns a `&str` that points into its input. The compiler
  checks that the result is never used after the input is gone.
- **Structs and `derive`.** `PricePoint { time, price }` is a small named type. `#[derive(Debug, PartialEq, ...)]`
  has the compiler generate printing and `==` for it.
- **Tests live next to the code** in a `#[cfg(test)] mod tests`, and `assert_eq!` prints both sides when
  they differ.

**Try it yourself**
1. Run `cargo test`, then break something on purpose (change `med * 2.0` to `med * 3.0`) and watch which
   test fails and what it prints. Undo it.
2. Add a test that `market_value(&[50.0])` is `Some(50.0)`.
3. Remove the `?` after `median(samples)` and read the compiler error. Rust's errors are usually very
   specific about what is wrong and how to fix it.
4. Change `median` to take `values: Vec<f64>` (owned instead of borrowed) and see what breaks in the callers.
