# Midas in Rust

The Rust rewrite of the portal (`tools/portal.py` + `tools/portal.html`) as a native Windows app.
The plan: **Tauri** for the window (it reuses `portal.html`), **SQLite** (`rusqlite`) for scan
history, and a shared core library. The Python portal is the reference: the Rust code must give
the same search results and market values.

```
rust/
├── Cargo.toml          the workspace: lists the crates below
├── midas-core/         library: price logic, loading Midas.lua, the query language, search
│   ├── Cargo.toml
│   └── src/
│       ├── lib.rs      the crate root: declares the modules
│       ├── prices.rs   market value, trend, AH labels + their tests
│       ├── saved.rs    SavedVariables/Midas.lua -> typed structs + their tests
│       ├── query.rs    the search language: parse `herb mv>5g g:flasks`, match rows
│       ├── data.rs     rows per item, price history, groups, the search itself, loading everything
│       └── archive.rs  the scan archive midas.sqlite: read history, add new scans
├── midas-cli/          the `midas` command
│   └── src/main.rs
└── midas-app/          the desktop app (Tauri): tools/portal.html in a native window
    ├── build.rs        copies the page into ui/, then Tauri's own build step
    ├── tauri.conf.json window, security (CSP) and installer settings
    ├── capabilities/   what the page is allowed to call
    ├── icons/          the gold coin, at the sizes Tauri wants
    └── src/main.rs
```
Coming next: step 5b, connecting the app's page to midas-core.

## Commands (run from this `rust/` folder)
```powershell
cargo test                               # build and run every test
cargo test trend                         # only tests whose name contains "trend"
cargo clippy --all-targets -- -D warnings  # the linter: catches common mistakes and style issues
cargo fmt                                # format all code the standard way
cargo doc --open                         # build the docs from the /// comments and open them
cargo run -p midas-cli -- stats          # run the midas command (everything after -- goes to it)
cargo run -p midas-cli --release -- stats  # same, optimized (slower to build, much faster to run)
cargo run -p midas-cli --release -- search herb "mv>5g" --sort mv --desc  # quote words with < or >
cargo run -p midas-cli --release -- search --help                         # every search option
cargo run -p midas-cli --release -- archive  # add new scans from Midas.lua to midas.sqlite
```
The build output goes into `rust/target/` (ignored by git). The first build compiles Lua and SQLite
from C source, so it takes a minute or two; after that only changed code is rebuilt.

The `midas` command finds the game at `D:\Blizzard Games\World of Warcraft\_forever_`; set `WOW_DIR`
to point it elsewhere, or pass a file: `midas stats path\to\Midas.lua`.

**Scan history** lives in `midas.sqlite` at the root of the repo (ignored by git), in the same format
`tools/ingest.py` writes; `MIDAS_DB` or `--db <path>` points elsewhere. `search` and `stats` only read it;
`midas archive` adds the scans waiting in `Midas.lua` (safe to run any time, nothing is added twice).
Use one archive per machine and let one tool write to it: SQLite over a network path (like `\\wsl$`) can
corrupt with two writers.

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

### Lesson 2: crates from crates.io, `Result`, enums, traits, serde (PR: load Midas.lua)
Read `midas-core/src/saved.rs`, then `midas-cli/src/main.rs`. New ideas:

- **Dependencies.** `cargo add mlua --features lua54,vendored,serialize` added a line to `Cargo.toml`.
  *Features* switch on optional parts of a crate: Lua 5.4, built from C source (`vendored`, so you don't
  need Lua installed), with serde support. `Cargo.lock` pins the exact versions so every build is identical.
- **Running Lua inside Rust, safely.** The file is executed by a real Lua interpreter, then the
  `MidasDB` table is converted. The interpreter has *no* standard libraries (`StdLib::NONE`), so even a
  tampered file can't run commands. There's a test for that.
- **serde and `derive`.** `#[derive(Deserialize)]` generates the code that fills a struct from data
  (Lua tables here, JSON later for the Tauri page). `#[serde(rename = "m")]` maps short Lua keys to
  readable field names, and `#[serde(default)]` fills missing keys with empty values.
- **`HashMap<K, V>`**, Rust's dictionary. `db.prices["6933|1|Alliance"][&2447]` reads like Python.
- **Enums with data.** `GroupEntry` is `Item { id }` *or* `Query { text }` *or* `Unknown`. `match` has to
  handle every variant, and `matches!(value, Pattern)` is a quick yes/no check.
- **`Result<T, E>` and custom errors.** Rust has no exceptions: `load_file` returns `Ok(MidasDb)` or
  `Err(LoadError)`. `LoadError` is our own enum, and `map_err` + `?` convert and pass errors upward.
- **Traits.** A trait is a set of abilities a type can have. `impl Display for LoadError` defines how the
  error prints, and `impl From<Vec<f64>> for ScanItem` defines how to build one from a list (serde uses it).
- **A binary crate.** `midas-cli` has a `main` function and depends on `midas-core` by path. `main`
  returns `ExitCode` so scripts can tell success from failure.
- **Slice patterns in `match`.** `match args.as_slice() { [cmd] => ..., [cmd, path] => ... }` matches
  on the *shape* of the argument list.
- **`if let` / `let ... else`.** These are short forms of `match` for when only one case matters.
- **Debug vs release builds.** `cargo run` builds quickly with checks on. `--release` optimizes:
  loading the 3.9 MB file takes about 0.1 s, against about 1.5 s for the Python version.

**Try it yourself**
1. Run `cargo run -p midas-cli --release -- stats` and compare with what you know is in game.
2. Add the item count of the *oldest* waiting scan to the summary (hint: `min_by_key`).
3. Delete the `Unknown` variant from `GroupEntry` and run the tests. Every test that loads the sample
   now fails: read the error to see which group entry serde no longer understands.
4. Make `stats` print the 5 most expensive items by market value. Use `midas_core::prices::market_value`
   on each record's `history` and `db.names` for the name (hint: collect into a `Vec`, then
   `sort_by(|a, b| b.1.total_cmp(&a.1))`).

### Lesson 3: methods, strings, `Option` tools, collections, sorting, clap (PR: search language)
Read `midas-core/src/query.rs`, then `midas-core/src/data.rs`, then the `search` part of `midas-cli/src/main.rs`.

- **Methods with `impl`.** `impl Field { fn parse_value(self, ...) }` attaches functions to a type, called with a
  dot: `field.parse_value("5g")`. `self` takes the value (fine for small `Copy` types like these enums),
  `&self` borrows it, `&mut self` borrows it so it can be changed (`History::add_scan`).
- **Enums without data** (`Field`, `Op`) next to Lesson 2's enums with data. Matching on them turns the Python
  lookup tables (`FIELDS`, `OPS`) into `match` statements the compiler checks for missing cases.
- **Strings: bytes vs characters.** A `&str` is UTF-8 bytes. `find` and `split_at` work with byte positions,
  which is safe here because they come from `find` itself. To count or cut *characters* (`truncate` in
  main.rs), use `.chars()`. Slicing a string in the middle of a multi-byte letter would panic.
- **`Option` helpers instead of `if`s.** `.ok()` (Result to Option), `.map()`, `.and_then()`, `.unwrap_or()`,
  `.then_some()`, `.is_none_or()`, plus `?` inside functions that return `Option`. `parse_filter` reads top
  to bottom as "each step must succeed, otherwise it's not a filter".
- **Collections.** `HashSet` (group members), `BTreeMap` (price points kept sorted by time), and the *entry API*:
  `map.entry(key).or_default().push(x)` means "get the list for this key, creating it if needed".
- **Sorting.** `sort_by_key` for simple keys, `sort_by` with a comparator returning `Ordering` (`Less`, `Equal`,
  `Greater`) for the rest. `.reverse()` flips one, `.then()` breaks ties. Floats use `total_cmp`, as in Lesson 1.
- **Struct update syntax.** `MidasDb { active_ah: ..., ..Default::default() }` sets some fields and fills the rest.
- **clap and derive macros.** `#[derive(Parser)]` on a struct and `#[derive(Subcommand)]` on an enum describe
  the command line. clap writes the parsing, the errors and `--help` from them, and the `///` comments become
  the help text. `impl From<SortArg> for SortKey` keeps clap's types out of the core library, and gives `.into()`.

**Checked against Python:** a script ran 17 queries through both `midas search --tsv` and the Python portal's
`Data.search` on the real `Midas.lua`. Totals, items, prices, quantities, trends and sort order were identical.

**Try it yourself**
1. `midas search g:herbs --sort trend` and compare with the Herbs group in the portal or in game.
2. Add a `name` field so `name=peacebloom` matches the exact name only (hint: a new `Field` variant needs a
   string value, so the filter's `value` can't stay an `f64`; try an enum for it).
3. In `money()` (main.rs), show copper too for small gold amounts (`1g 05s 20c`) and see which tests or
   outputs change.
4. Add an `--ah` value that doesn't exist (`--ah Horde`) and follow in `Data::search` why you still get results.

### Lesson 4: C libraries, SQL, `Result` everywhere, transactions (PR: scan history)
Read `midas-core/src/archive.rs`, then `load` in `midas-core/src/data.rs`, then `archive_scans` and `stats` in
`midas-cli/src/main.rs`.

- **A crate that wraps C.** `rusqlite` with the `bundled` feature compiles SQLite itself into the program, so
  there's nothing to install. It's the same idea as Lua in Lesson 2, and why the first build takes longer.
- **SQL from Rust.** `execute` runs a statement, `query_row` reads one row, `prepare` + `query_map` reads many.
  Values always go in through placeholders (`?1`, `params![...]`), never by pasting them into the SQL text, so
  data can't be mistaken for SQL.
- **`Result` all the way through.** Almost every database call can fail, so almost every line ends in `?`.
  `query_map` gives an iterator of `Result`s, and `.collect::<Result<Vec<_>>>()` turns "many results" into
  "one result with many values", stopping at the first error. `.optional()` (from the `OptionalExtension`
  trait) turns "no row" into `Ok(None)`.
- **Errors you report vs errors you stop for.** `archive.rs` returns `rusqlite::Result` and lets the caller
  decide. `data::load` decides: it never fails as a whole, it collects problems in `LoadReport::warnings`
  (like the Python portal), and the CLI prints them as notes.
- **Transactions.** `con.transaction()` ... `tx.commit()`: all the inserts for a run appear together or not
  at all. A transaction that's dropped without `commit` rolls back by itself. That's Rust's *drop*: cleanup
  code that runs when a value goes out of scope.
- **`&mut` for writing.** `archive(con: &mut Connection, ...)` needs a mutable borrow because starting a
  transaction changes the connection's state. Reading (`load_history(con: &Connection, ...)`) only needs `&`.
- **Compile-time values.** `env!("CARGO_MANIFEST_DIR")` is filled in by the compiler, which is how the default
  database path finds the repo root. `ancestors().nth(2)` walks two folders up.
- **Nested patterns.** `Ok(Some(con)) => ...` matches "opening worked *and* the file existed" in one arm.
- **Modules that use each other.** `data` uses `archive`, and `archive` uses `data::History`. Within one crate
  that's fine.

**Checked against Python** (scratch scripts, not in the repo):
- **Archiving:** `midas archive` and `ingest.archive` each filled an empty database from your real
  `Midas.lua`. Both added 12 scans and 83,466 item prices, and every row, the stored context and even the
  SQLite column types were identical.
- **Search with history:** the 17-query comparison from Lesson 3, now with `midas.sqlite` on both sides,
  is identical again. That includes every 7-day trend.

**Try it yourself**
1. `midas stats` shows the archive summary. Then `/reload` in game after a scan, run `midas archive`, and
   watch the count grow.
2. Write a `midas history <item id>` command that prints every archived price of one item (hint:
   `Data::item_points` already returns them, oldest first).
3. Make `archive()` return the number of *item prices* added as well as scans (hint: return a tuple or a
   small struct).
4. Remove `tx.commit()?;` and run the tests. Which fail, and why? (Look up what happens when a `Transaction`
   is dropped.)

### Lesson 5a: a Tauri window (PR: desktop app, part 1)
Read `midas-app/Cargo.toml`, `build.rs`, `src/main.rs`, `tauri.conf.json` and `capabilities/default.json`.

- **How a Tauri app is laid out.** A Rust program (`src/main.rs`) opens a native window that shows web pages
  using the browser engine built into Windows (WebView2). The page is your normal HTML/CSS/JS, and in step 5b
  it asks Rust for data instead of a web server.
- **`build.rs`, a build script.** Cargo runs it *before* compiling the crate. Here it copies
  `tools/portal.html` to `ui/index.html`, so the Python portal and the app share one page, and then calls
  `tauri_build::build()`. `[build-dependencies]` in Cargo.toml are the crates only the build script uses.
- **Macros that read files at compile time.** `tauri::generate_context!()` reads `tauri.conf.json` and bakes
  the config and everything in `ui/` into the .exe. The app doesn't need the files at run time.
- **Conditional attributes.** `#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]` hides the
  console window in release builds only. `#!` (with `!`) applies to the whole crate, `#[...]` to the next item.
- **Security in two layers:**
  - **Capabilities** (`capabilities/default.json`): Tauri allows the page nothing unless it's listed. It only
    has `core:default` now, and 5b will add our own commands.
  - **CSP** (`csp` in tauri.conf.json): the browser's own rule list. Scripts only come from the app itself,
    and nothing is loaded from the internet. Tauri adds hashes of the page's inline script automatically.
- **Icons.** `icons/` holds the coin at the sizes Tauri wants. `icon.ico` is embedded into the .exe by the
  build script, so it shows in the taskbar and Explorer.

Run it from this folder (the first build takes several minutes; later ones are quick):
```powershell
cargo run -p midas-app
```
**What you should see:** a "Midas" window with the portal page: header, menu, styling. The data areas say
they can't load. That's expected, because the page still calls `/api/...` and step 5b answers those calls
from Rust.

**Try it yourself**
1. Change the window's `width`, `height` or `title` in `tauri.conf.json` and run again.
2. Make a small visible change in `tools/portal.html` (the `<title>` text) and run `cargo run -p midas-app`.
   The build script copies it in, so the app shows it without any other step.
3. Set `"csp": null`, run the app, and press F12 (devtools open in debug builds). Then restore the CSP and
   look for errors in the Console tab. The CSP is what blocks a page from loading anything it shouldn't.
