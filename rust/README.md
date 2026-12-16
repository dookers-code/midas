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
│       ├── archive.rs  the scan archive midas.sqlite: read history, add new scans
│       └── portal.rs   what the page asks for (state, item, groups, scans, logs) as JSON, reload on change
│   └── examples/
│       └── portal_json.rs  prints any portal view as JSON (for comparing with Python)
├── midas-cli/          the `midas` command
│   └── src/main.rs
└── midas-app/          the desktop app (Tauri): tools/portal.html in a native window
    ├── build.rs        copies the page into ui/, then Tauri's own build step
    ├── tauri.conf.json window, security (CSP) and installer settings
    ├── capabilities/   what the page is allowed to call
    ├── icons/          the gold coin, at the sizes Tauri wants
    └── src/main.rs
```
The app is complete as a portal replacement. Later ideas: character pages (needs a snapshot module in the
addon) and Blizzard API snapshots (see docs/FEATURES.md).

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
cargo run -p midas-app                   # the desktop app
cargo run -p midas-core --example portal_json -- item 2447  # one portal view as JSON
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

### Lesson 5b: commands, shared state, serde both ways (PR: desktop app, part 2)
Read `midas-core/src/portal.rs` first, then `midas-app/src/main.rs`, then the `api()` function in
`tools/portal.html`.

- **Serde in the other direction.** Step 2 used `Deserialize` to read Lua tables into structs. Now
  `#[derive(Serialize)]` turns structs *into* JSON for the page. The page was written for the Python portal's
  short keys, so:
  - `#[serde(rename = "m")]` renames one field (the Rust code still says `min`).
  - `#[serde(rename_all = "camelCase")]` renames every field of a struct (`loaded_at` → `loadedAt`).
  - `#[serde(flatten)]` on a `HashMap` (in `LastScan`) collects every key the struct doesn't name, so nothing
    from the file gets lost on the way to the page.
  - `Option<T>` becomes `null` when it's `None`, which the page shows as "–".
- **Tauri commands.** A `#[tauri::command]` function can be called from JavaScript by name:
  `invoke("item", { id: 2447 })`. Tauri reads the arguments out of the JSON with serde and turns the return value
  back into JSON. A `Result<T, String>` return means an `Err` arrives in JavaScript as a rejected promise.
  `generate_handler![...]` lists the commands the page may call.
- **Shared state: `Mutex`, `Send` and `Sync`.** Commands can run at the same time on different threads, and all
  of them need the one `Portal`. Rust only lets a value be shared between threads if its type says that's safe:
  - `Send` means a value may *move* to another thread.
  - `Sync` means *references* to it may be shared between threads.
  
  The compiler works these out by itself and refuses to build anything that breaks them. `Mutex<Portal>` is
  `Sync`: `lock()` hands out one guard at a time, and the guard unlocks when it goes out of scope (no "forgot to
  unlock" bugs). `.manage(Mutex::new(portal))` gives it to Tauri, and each command asks for `State<'_, Mutex<Portal>>`.
- **Poisoning.** If a thread panics while holding the lock, the mutex is *poisoned* and `lock()` returns `Err`.
  `fn lock` turns that into a message for the page instead of crashing the app.
- **`async` commands.** A plain command runs on the window's own thread, so a 2-second load would freeze the
  window. An `async fn` command runs on Tauri's thread pool instead.
- **Borrowing parts of a struct.** `Portal::current` borrows `self.snapshot` mutably while a closure reads
  `self.archive_path`. Rust allows this because the two fields don't overlap. A method call like `self.load()`
  in the closure would borrow *all* of `self` and fail to compile. `get_or_insert_with` fills an `Option` only
  when it's empty.
- **`LazyLock` statics.** `static TEXTURE: LazyLock<Regex>` compiles each log-cleaning pattern once, the first
  time it's used, and is safe if two threads get there at the same moment.
- **Examples.** `midas-core/examples/portal_json.rs` is a small extra program that uses the library like any
  other crate would. `cargo run -p midas-core --example portal_json -- state` runs it.

**Checked against Python.** I ran `portal_json` and the Python `Data` class on the same `Midas.lua` and a copy of
`midas.sqlite`, then compared the JSON key by key. `state`, `scans`, `logs`, `groups`, five searches and 43 item
pages were all identical. The items were random ones plus ones with listings, long histories, big trends and
groups. I also opened the real app window with remote debugging on and walked every view: items, an item page,
groups, scans, logs, a filtered search and the Reload button. There were no console errors.

**Known difference.** If a list in `Midas.lua` has a hole (`[1] = "a", [3] = "c"`), loading stops at the hole,
while Python skips the gap and keeps `"c"`. Your current file has no holes (logs and scans compare identical),
and the addon doesn't write them, so this is noted rather than fixed.

Run it:
```powershell
cargo run -p midas-app
```
**What you should see:** your items in the Items table, the AH picker, "scan Xh ago / read just now" in the
header, and every tab working. `/reload` in game, then click another tab in the app: the header's "read" time
resets, because every request checks whether Midas.lua changed. The Scans page says "Archiving is off". That's
expected: the app only reads the archive for now, and step 5c turns archiving on.

**Try it yourself**
1. Add a `"count"` field to `GroupView` (the number of items) with `#[derive(Serialize)]` doing the work, and
   check it with `portal_json -- groups`.
2. Write a command `item_name(id: u32) -> Result<Option<String>, String>` and call it from the devtools console
   (F12): `await window.__TAURI__.core.invoke("item_name", { id: 2447 })`.
3. Remove `async` from the `state` command, make the load slow (open a big Midas.lua), and notice the window
   freeze while it loads.
4. Change `"${1}${2}"` in `plain` to `"${1} ${2}"` and run `cargo test plain`. Which assertion catches it? (The
   test line copied from Python didn't: its coins have no space before them.)

### Lesson 5c: threads, events, release builds (PR: desktop app, part 3)
Read `fn watch` and the `setup` call in `midas-app/src/main.rs`, then `Portal::files_changed` in
`midas-core/src/portal.rs`.

- **Starting a thread.** `std::thread::spawn(move || watch(handle))` runs `watch` alongside everything else.
  The closure must own everything it uses (`move`), because the thread can outlive the function that started
  it. Rust calls that requirement `'static`: nothing borrowed from a stack frame that might be gone. That's why
  the code clones an `AppHandle` (a cheap reference to the running app) and moves the clone in.
- **Commands vs events.** A command is the page asking Rust something and waiting for the answer. An *event* is
  Rust telling the page something without being asked: `app.emit("data-changed", ())` on the Rust side, and
  `window.__TAURI__.event.listen("data-changed", ...)` on the page. `core:default` in the capabilities already
  allows listening.
- **Traits must be in scope.** `emit` comes from the `Emitter` trait and `state` from `Manager`. Calling
  `app.emit(...)` without `use tauri::Emitter` fails with "method not found", even though `AppHandle`
  implements it. The compiler's error message suggests the `use` line.
- **`drop` to unlock early.** A `MutexGuard` unlocks when it's dropped. `drop(p)` does that before emitting,
  so the page's next commands don't wait on a lock the watcher no longer needs.
- **Polling instead of a file-watching crate.** Checking two file times every 2 seconds costs nothing, needs
  no new dependency, and also works if the game folder is on a network drive. A watcher crate like `notify` is
  the better choice when watching many files.
- **Archiving on load.** The app now uses `ArchiveMode::AddNewScans`, so each `/reload` adds new scans to
  `midas.sqlite`, as `midas archive` does. Keep one writer per database: the app and `midas archive` on this
  Windows copy are fine one after the other, but don't point the Python portal at the same file.
- **Release builds and the installer.** `cargo tauri build` compiles with `--release` (optimized, no console
  window thanks to the `cfg_attr` from Lesson 5a) and bundles an `.msi` with the WiX toolset. Tauri downloads
  WiX the first time. `bundle.targets` in `tauri.conf.json` says which installers to make.
- **Paths baked in at compile time.** `archive::default_path()` uses `env!("CARGO_MANIFEST_DIR")`, so the
  installed app on this machine still finds `F:\WoW Stuff\midas\midas.sqlite`. On another machine, set `MIDAS_DB`.

**Checked:** with `WOW_DIR` and `MIDAS_DB` pointed at scratch copies, the app archived the one scan still
waiting in Midas.lua (13 of 13 archived, `addedOnLoad: 1`). Touching the copy of Midas.lua made the page receive
one `data-changed` event within the 2-second poll. The data reloaded and nothing was archived twice.

Install or update the app (once first: `cargo install tauri-cli --version "^2" --locked`, which takes a few
minutes). From the repo root:
```powershell
powershell -ExecutionPolicy Bypass -File tools\install-app.ps1 -Launch
```
It builds the release app, closes Midas if it's running, and runs the installer silently. The installer is NSIS
for this Windows user only (`bundle.windows.nsis.installMode: "currentUser"` in `tauri.conf.json`), so there's no
admin prompt, and each run replaces the old copy in place. Run it again after each merge that changes the app.
`-SkipBuild` reinstalls the last build. The installer itself lands in `rust\target\release\bundle\nsis\`.

**What you should see:** leave the app open, `/reload` in game, and within a couple of seconds the page redraws
on its own with "read just now". After a scan, the Scans page shows the new scan as archived.

**Try it yourself**
1. Change `WATCH_EVERY` to 10 seconds, `/reload` in game, and time how long the app takes to notice.
2. Make the event carry data: emit `p.current().state(portal::now())` instead of `()`, and in the page read it
   from `event.payload` (log it to the console).
3. Comment out `use tauri::Emitter` and read the compiler's error. What does it suggest?
4. Replace the polling loop with the `notify` crate (`RecommendedWatcher` on the SavedVariables folder). Which
   one do you prefer, and why?

### Lesson 6b: modules of your own, iterators, `u64`, `serde(skip)` (PR: character pages)
Read `midas-core/src/chars.rs` top to bottom, then `CharRec` and `load_file` in `midas-core/src/saved.rs`.

- **A new module.** `pub mod chars;` in `lib.rs` plus the file `src/chars.rs` is all a module takes. Inside,
  `use crate::data::Data` reaches a sibling module: `crate` means "this library's root". The app imports it
  as `midas_core::chars::CharsView`.
- **Iterators do the adding up.** `chars.iter().map(|c| c.gold + c.mail_gold).sum()` walks the cards, turns
  each into a number and adds them, with no loop variable to get wrong. `.filter(...)` keeps some items,
  `.count()` counts them, and `.collect()` builds whatever the type asks for: a `Vec`, or a `HashMap` from
  `(key, value)` pairs, as in `price_table`.
- **Iterators are lazy.** `let active = rec.auctions.iter().filter(|a| !a.sold);` does nothing yet. It is a
  recipe, run when something consumes it. `active.clone().map(...).sum()` runs one copy of the recipe and
  `active.count()` runs another. Using `active` twice without `clone()` fails to compile, because the first
  use consumes it.
- **`Option` all the way down.** `ah_for` returns `Option<&str>`: a character on a server with no price data
  has no AH. Inside it, `rec.server.as_deref()?` returns `None` at once if there's no server. `account_of`
  chains `parent()`, `and_then`, `map` and `unwrap_or_default` instead of nesting `if let`s.
- **Picking number types.** Gold is `u64` (unsigned, 64-bit): it can't be negative, and 64 bits hold far
  more copper than exists. Item counts are `u32`. Rust never converts between them silently:
  `u64::from(a.qty)` widens a `u32` (always safe), and `f64::from(count)` makes a float for pricing. Going
  back down from `f64` takes `as u64`, which is explicit because it can lose the fraction (hence `.round()`
  first).
- **`#[serde(skip)]`.** `CharRec::account` isn't in `Midas.lua`. The file's folder name says which account it
  is. `skip` tells serde to ignore that field when reading, and `load_file` fills it in afterwards through
  `values_mut()`.
- **Sorting with `cmp` and `then_with`.** `b.value.cmp(&a.value)` compares the other way round, so the largest
  comes first. `.then_with(|| a.name.cmp(&b.name))` breaks ties, which keeps the order the same every time
  even though a `HashMap` iterates in random order.
- **No Python reference this time.** The Python portal has no character pages, so the tests in `chars.rs` are
  the reference. The page shows the Characters tab only when `window.__TAURI__` exists.

**Checked:** on the real files (two accounts), `portal_json -- chars` gives Fookie 750g 50s with 30g 66s in
items and 77g 66s on the AH (2 auctions), and Wooker on server 6923 priced from his own AH. `portal_json --
holdings vial` finds 30 Crystal Vials in Fookie's bags and 9 in his bank. The page was checked in a browser
with a stand-in for Tauri that answered from those JSON dumps, and in the app window over the WebView's debugging port (both cards, the totals, 100 holdings rows).

```powershell
cargo run -p midas-core --example portal_json -- chars
cargo run -p midas-core --example portal_json -- holdings icecap
cargo run -p midas-app
```

**What you should see:** a Characters tab. It has total tiles, one card per character (gold, item value, AH,
professions, when each place was last seen), a gold chart, and a "Where is it?" box that lists your most
valuable holdings when empty.

**Try it yourself**
1. In `card`, delete `.clone()` from `active.clone().map(...)` and read the compiler's error. Which word in it
   tells you the iterator was used up?
2. Add `bank_value` to `CharCard`: price `rec.bank` on its own with `value_of`, and show it on the card.
3. Fookie's gold history starts with three 0 samples from before the #16 fix. Write a function that drops 0
   samples that come before the first non-zero one, and a test for it. Is that rule safe for a brand-new
   character, or one that really spent everything?
4. Make `where_is` also match item IDs given as `item:2447`. Add a test first, watch it fail, then make it pass.

### Lesson 7: `as` casts, `INSERT OR IGNORE`, scopes that end a borrow, `serde(flatten)` (PR: ledger page)
Read `midas-core/src/ledger.rs` top to bottom, then `LedgerEntry` in `saved.rs` and the two `ledger::` calls in
`load` (`data.rs`).

- **Renaming fields for serde.** The addon saves short keys (`k`, `q`, `tot`) to keep `Midas.lua` small.
  `#[serde(rename = "q")] pub qty` reads the short key into a readable field name. Going out to the page,
  `EntryFields` uses the long names, and `#[serde(flatten)]` puts its fields directly into `EntryView`'s JSON,
  next to `char`, instead of nesting them under an `entry` key.
- **`u64` meets SQLite.** SQLite's whole numbers are signed 64-bit, and rusqlite refuses a `u64` (one above
  `i64::MAX` wouldn't fit). The fix is two small functions, `sql` and `copper`, that convert with `as`. `as`
  never fails: it wraps or cuts silently. That's fine for copper amounts, which come nowhere near the limit,
  but it's why `as` stays in two small, commented places instead of being scattered around.
- **Signed where it can go negative.** `Flow::net` is `i64`, because you can spend more than you receive.
  Subtracting two `u64`s that would go below zero panics in a debug build. `saturating_sub` stops at 0
  instead, which suits "amount minus cut", where the result can't really be negative.
- **`INSERT OR IGNORE` and a primary key do the deduplication.** `key()` builds one text per entry. The
  database refuses a second row with the same key, `OR IGNORE` turns that refusal into "skip", and `execute`
  returns how many rows it changed (0 or 1), so `added += ...` counts only new ones. Running it twice adds
  nothing, which the first test checks.
- **A block to end a borrow.** In `archive`, the prepared statement borrows the transaction `tx`.
  `tx.commit()` takes `tx` by value (it's used up), which the compiler refuses while something still borrows
  it. The extra `{ ... }` around the statement ends the borrow before `commit`.
- **`HashSet::insert` answers a question.** It returns `false` when the value was already there, so
  `if seen.insert(key) { list.push(e) }` adds each entry once in a single step (`combine`).
- **Struct update syntax in tests.** `LedgerEntry { cut: Some(50), ..e(300, "sale", ...) }` takes every field
  from the value after `..` except the ones written out. It keeps the test data short.
- **An old database without the table.** The example opens `midas.sqlite` read-only, so it can't create the
  new table. `load` asks `sqlite_master` (SQLite's list of its own tables) first and returns an empty ledger
  instead of an error.

**Checked:** `portal_json -- ledger` and the app on the real files show Wooker's buy (5c) and post (1c deposit),
net −6c. After one app start, both rows are in `midas.sqlite`. The page was
checked in a browser with a stand-in for Tauri, using sample data with sales and an item Midas didn't know.

```powershell
cargo run -p midas-core --example portal_json -- ledger
cargo run -p midas-app
```

**What you should see:** a Ledger tab. It has tiles for spent, deposits, received and net, then tables by day,
by item, and the 200 newest entries. Losses show in red with a minus sign.

**Try it yourself**
1. Remove the `{` and `}` around the prepared statement in `archive` and read the error. Which line does it say
   still borrows `tx`?
2. Change `net` in `Flow` to `u64` and `self.net` to `self.received - self.spent - self.deposits`. It compiles.
   Run `cargo test money_in_and_out` and read the panic: what does "attempt to subtract with overflow" mean?
   Then undo it.
3. Add `cancelled: u64` (items cancelled) to `Flow` and show it in the By item table.
4. Write a test that two characters' identical buys at the same second are both kept. Which part of `key()`
   makes that work?

### Lesson 8: lifetimes, ordered enums, float sorting, `let ... else` (PR: crafting pages)
Read `midas-core/src/crafting.rs` from `Prices` to `evaluate`, then compare `evaluate` with `R.Evaluate` in
`Midas/Crafts.lua`: same steps, same order.

- **A struct that borrows: lifetimes.** `Prices<'a>` holds references into the loaded data instead of copies.
  `'a` names how long that data lives, and the compiler checks that no `Prices` outlives it. `prices_for(data:
  &'a Data, ...) -> Prices<'a>` says "the result borrows from `data`". When the name doesn't matter, `'_` stands
  in for it (`impl Prices<'_>`).
- **An owner for tests.** The tests' `World` owns the price tables, and `world.prices()` lends them out as a
  `Prices<'_>`. A test can change a price (`w.min(118, 160.0)`), then borrow again. Changing it while a
  `Prices` still exists would fail to compile: the borrow checker catching a stale view of the data.
- **Enums that compare.** `#[derive(PartialOrd, Ord)]` on `Level { Good, Warn, Bad }` orders the variants by
  where they're written, so `Bad > Warn`. `sort_by_key(|w| Reverse(w.level))` sorts worst first: `Reverse`
  flips any order. `sort_by_key` is *stable* (equal items keep their order); Lua's `table.sort` isn't.
- **Sorting floats.** `f64` has no total order: `NaN` is neither smaller nor bigger than anything, so
  `Vec<f64>::sort()` doesn't compile. `a.total_cmp(&b)` gives a total order (NaN goes last) for `sort_by`.
- **`let ... else`.** `let Some(budget) = e.budget else { return out; };` unwraps or leaves the function, so
  the happy path isn't indented inside an `if let`.
- **Two-value matches.** `match (key(a), key(b)) { (Some(x), Some(y)) => ..., (Some(_), None) => Less, ... }`
  covers each combination once, and the compiler complains if one is missing. That's how "rows without a
  number go last, ascending or descending" stays correct.
- **Indexes instead of references while pushing.** The queue adds up reagents used by several recipes. It keeps
  `HashMap<ItemId, usize>` (a position in `out.reagents`) rather than references into the `Vec`. A reference
  into a `Vec` can't be held while pushing to it, because pushing may move everything to new memory.
- **The Lua code is the reference.** A scratch script ran the addon's own `R.Evaluate` (with its real
  `MarketValue`) on Fookie's saved file. All 105 known recipes came out identical to Rust to four decimals:
  cost, today's cost, both profits, the floor, the warning mark and the number of warnings.

```powershell
cargo run -p midas-core --example portal_json -- crafting
cargo run -p midas-core --example portal_json -- recipes Player-6933-00161842 Alchemy
cargo run -p midas-app
```

**What you should see:** a Crafting tab: professions as chips, recipes sorted by profit today (click a header
to sort, a recipe to see its reagents, break-even and warnings), and the queue with reagent totals.

**Try it yourself**
1. In `Level`, swap `Good` and `Bad`. Which test fails, and why does the order of the lines matter now?
2. Write `let mut v = vec![2.0, 1.0]; v.sort();` in a test and read the error. Which trait is missing?
3. Add `profit_each` to `RecipeRow`: profit today divided by `amount` (some recipes make several), and show
   it as a column.
4. The queue's "Have" uses the bags snapshot. Add the bank as a second column (`rec.bank`), without changing
   what "Buy" means. Test it first.

### Lesson 9: owned and borrowed side by side, `Option::or`, walking backwards (PR: what you paid)
Read `paid_for_stock` in `midas-core/src/ledger.rs`, then `prices_for` and the `cost_paid` lines in `evaluate`
(`midas-core/src/crafting.rs`).

- **A struct can mix borrowed and owned fields.** `Prices<'a>` borrows the price tables (they live in `Data`),
  but `paid` is a `HashMap` it owns. It's worked out for each character on the spot, so there's nothing in
  `Data` for it to point into. When the `Prices` is dropped, its `paid` map goes with it.
- **Walking a list backwards.** The ledger is oldest first. `entries.iter().rev()` walks it newest first
  without copying or reversing it. The rule "the units you hold are your newest buys" (older ones get used
  first) then needs no sorting.
- **Destructuring three `Option`s at once.** `let (Some(id), Some(qty), Some(total)) = (e.id, e.qty, e.total)
  else { continue };` keeps only entries that have all three, in one line.
- **`Option::or` for a fallback.** `part.paid.or(part.today)` is the paid price if there is one, else today's.
  `e.uses_paid |= part.paid.is_some()` sets a flag once any reagent used a paid price (`a |= b` is
  `a = a | b`).
- **An empty slice.** `data.db.ledger.get(guid).map_or(&[][..], |l| l.as_slice())`: a character with no ledger
  gets `&[]`, an empty slice, so the same code handles both cases.
- **Why only units you hold.** A recipe made from reagents you already own costs what you paid for them, not
  today's price. Reagents you'd still have to buy cost today's price either way, so only the stock gets the
  ledger price. Units with no recorded buy (farmed, or bought before the ledger or in Blizzard's own AH
  window) use today's price.

**Checked:** with a made-up stock and buys, the tests give the expected averages (5 held from buys of 2 at 300,
4 at 200 and 10 at 100: 240 each). Fookie's real data has no recorded buys yet, so his recipes show "–" under
"On your stock". It fills in as Midas records your purchases.

**What you should see:** in the Crafting tab, an "On your stock" column (profit today, using what you paid for
reagents you hold), a "You paid" column in each recipe's reagent table and in the queue, and a "Profit on your
stock" tile on the queue when it differs.

**Try it yourself**
1. Swap `.rev()` out of `paid_for_stock` and run `cargo test paid`. Which assertion fails, and what does the
   function compute instead?
2. Buys marked `unsure` (single items without a success event) count like the others. Make them count only
   when nothing else covers the stock, with a test.
3. Count buys from all your characters, not just this one (items move between alts by mail). What could go
   wrong when two characters bought the same item at different prices?

### Lesson 10: writing data out, plain values, safe file replacement (PR: price sync)
Read `midas-core/src/sync.rs`: `merge` first, then `write_value`, `plain`, and `replace_file`.

- **Merging as a pure function.** `merge(a, b) -> Rec` only reads its inputs and returns a new record, so the
  tests can check it without files or Lua, including that merging again changes nothing (*idempotent*). That
  matters here: you may sync many times.
- **`last_mut()` and `match` guards.** `Some(last) if t - last.t < SAMPLE_GAP => last.v = s.v` changes the last
  sample in place when the new one is too close, otherwise the `_` arm pushes. A guard (`if ...` after a
  pattern) adds a condition to a match arm.
- **Writing Lua.** `write_value` walks a Lua table and writes the game's own format: the list part as plain
  values, the other keys as `[key] = value`, CRLF line ends, strings escaped. `write!(out, "{n}")` writes
  formatted text into a `Vec<u8>` (`std::io::Write`), and `{}` on an `f64` gives the shortest text that reads
  back as exactly the same number.
- **Values tied to their Lua.** An mlua `Table` belongs to one Lua instance. Using it after that Lua is gone,
  or as a key in another Lua's table, panics. `plain()` copies a value into plain Rust enums (`Plain`, `Key`),
  which compare fine across instances. `Key` derives `Ord` to be a `BTreeMap` key. `f64` isn't `Ord`, so a
  key with a fraction is stored by its bits (`to_bits`).
- **Replacing a file safely.** Write to `Midas.lua.midas-sync.tmp`, read it back in a fresh Lua and compare with
  what was meant, check the app can load it, copy the original to `.midas-sync.bak`, then `rename` the temp
  file over the original. A rename is one step: a crash leaves the old file or the new one, never half of each.
- **Refusing when unsure.** `wow_running()` returns `true` when it can't tell, so a mistake means "not
  written", never "written while the game will overwrite it".
- **Remembering what was learned.** Whether two keys are one auction house is judged from scans taken within an
  hour of each other. The first real `--write` found none (the two accounts' last scans were hours apart), so it
  shared names but no prices. Now a link seen once is stored in `midas.sqlite` (`ah_links`) and holds on later
  syncs: `known_links` reads it, `remember_links` writes it with `INSERT OR REPLACE`.
- **A `thread_local!` switch for tests.** The tests must write files even when the game happens to be open on
  this computer. A per-thread flag lets them skip the check, without adding a public way around it.

**Checked:** on the real files, scans from both servers agree on 1,486 of 2,316 items above 10s (the same lowest
price), so `6923|1|Alliance` and `6933|1|Alliance` are one auction house. The dry run would give Wooker's file
289 more items and 3,892 item names. Both real files were also rewritten in memory and read back: every value
is the same, and the sizes even match the game's byte for byte (only the key order differs).

```powershell
cargo run -p midas-cli -- sync
cargo run -p midas-cli -- sync --write
```

**Try it yourself**
1. In `merge_tables`, change `merge(out.get(&id).unwrap_or(rec), rec)` back to cloning single records, and run
   `cargo test sync_two_files`. Why does the second sync find a change?
2. Add `--min-share 0.5` to `midas sync` to set the "same auction house" share, and pass it down to `compare`.
3. `write_value` sorts keys; the game doesn't. Why is sorting useful for us, even though the game ignores order?

### Lesson 11: medians, sliding windows, and testing what you meant (PR: best day to buy and sell)
Read `midas-core/src/timing.rs`: `ratios`, then `week`.

- **A median instead of an average.** One absurd listing pulls an average anywhere; it barely moves a median.
  `median` sorts with `f64::total_cmp`, because `f64` has no plain `Ord` (NaN isn't less or greater than
  anything) and `sort` needs a total order.
- **A sliding window.** `ratios` compares each price with the median of the scans 3½ days either side. The
  window's two ends (`lo`, `hi`) only ever move forward, so the whole pass is quick however long the history.
- **`div_euclid` and `rem_euclid`.** `-1 / 86400` is 0 in Rust (it rounds towards zero); `(-1i64).div_euclid(86400)`
  is -1 (it rounds down). For "which day is this time on", rounding down is what you want.
- **Tuple keys and `BTreeMap::range`.** `(day, week)` keys sort by day first, so `range((day, MIN)..=(day, MAX))`
  is every week of one day, in order.
- **The borrow checker, for real.** In `Snapshot::timing`, `weeks` holds references into `items`. Moving `items`
  (with `into_iter()`) while `weeks` is still used later is refused: `cannot move out of items because it is
  borrowed`. The fix was to use `weeks` first (count `enough`), then move.
- **Testing the rule, not just the output.** The first tests passed, but breaking the "same order every week"
  rule on purpose didn't fail any of them: the test data failed for another reason. `a_day_order_must_hold_every_week`
  and `a_steep_trend_hides_the_week` are built so that only that one rule decides. Break the rule, and that
  test fails.
- **What the real data taught.** At first gear and recipes topped the list with 1,000% swings: one cheap listing
  on a Monday, twice, looked like a pattern. A crash (1g to 80c in two weeks) looked like one too. Hence the
  rules that a point needs scans on both sides, a steady price (under 2x drift), the same order every week, and
  100+ listed for the ranking.
- **A page bug from the security policy.** The bars drew in a browser but not in the app: Tauri adds hashes for
  the page's own `<style>`, and with a hash present the browser ignores `'unsafe-inline'`, so every
  `style="..."` attribute was dropped. `h()` now sets `el.style.cssText`, which the policy allows.

**Try it yourself**
1. Change `MAX_DRIFT` to 5.0 and run `cargo test timing`. Which test fails, and why?
2. Add the hour of day: group by `(t + offset).rem_euclid(DAY) / 3600` into four 6-hour blocks.
3. `weekday` counts from Thursday because 1 January 1970 was one. Work out by hand which weekday Unix time
   1,797,400,000 is, then check it with a test.

### Lesson 12: one function for two programs, a guard in a block, `#[cfg]` (PR: the Sync button)

The Scans page in the app has a **Sync prices between accounts** section. It runs a dry run as the page
opens and shows what each account's `Midas.lua` would gain. With the game closed, **Sync now**, then
**Confirm**, writes the files, exactly as `midas sync --write` does.

- **One function, two callers.** The CLI used to find the files, open the archive, sync and store the links
  itself. That moved into `sync::run_all`, which `midas sync` and the app's `sync_accounts` command both call,
  so the two can't drift apart. The same goes for the words: `Link::verdict` is a method that both print.
- **A method on your own struct.** `impl Link { pub fn verdict(&self) -> &'static str }` adds a method to
  `Link`. `&self` borrows the link it's called on. `&'static str` means "a string that lives for the whole
  program": the four answers are string literals baked into the binary, so no allocation is needed.
- **A block that ends a lock.** In `sync_accounts`, the lock is taken inside `{ ... }`, and the paths are copied
  out with `to_path_buf()`. The guard dies at the closing brace, before the slow sync starts, so the other
  commands (the page loading) don't wait two seconds for it. The copy is needed because `paths()` returns
  `&Path` references that borrow from the `Portal`, and a borrow can't outlive the guard it came through.
- **Returning two references.** `Portal::paths(&self) -> (&Path, &Path)` hands out a tuple of borrows. Rust works
  out that both borrow from `self` (lifetime elision), so nothing needs writing out.
- **`#[cfg(windows)]` and extension traits.** `wow_running()` runs `tasklist`. From the app, which has no console,
  Windows would flash a black console window each time. `creation_flags(CREATE_NO_WINDOW)` stops that, but the
  method only exists on Windows, through the `std::os::windows::process::CommandExt` trait. `#[cfg(windows)]`
  compiles the block only there, so the crate still builds on Linux. It's the same pattern as Lesson 5a's
  `cfg_attr`, applied to a block.
- **`zip`.** The CLI walks the links and their verdicts side by side:
  `report.links.iter().zip(&run.verdicts)` gives pairs until either runs out.
- **The page waits for a second click.** **Sync now** becomes **Confirm: write 2 files**, the same idea as Buy
  and Confirm in the addon. After a write the files change, the app's watcher reloads them, and the page redraws.
  A small `lastSync` variable keeps "Synced just now" on screen through that redraw.

**What you should see:** with the game running, the section shows what would change and "Quit the game to
sync". Quit the game, press **Check again**, then **Sync now** and **Confirm**. It says "Synced just now", and
running the check again says "Nothing to sync".

**Try it yourself**
1. Change `verdict` to return a `String` built with `format!` that includes the item counts. What else has to
   change, and why can't it stay `&'static str`?
2. Drop the block: take the lock with `let p = lock(&portal)?;`, then `let (wow, db) = p.paths();`, and pass those
   to `sync::run_all` directly. It compiles (no `to_path_buf` needed now). Why is it worse anyway?
3. Remove `#[cfg(windows)]` from the block in `wow_running` and imagine building on Linux: which line would fail?

### Lesson 13: `Option`s in iterators, `matches!`, slices (PR: market value from the last week)

Market value now looks only at the week before an item's newest sample: `prices::recent_samples`, then the usual
`market_value`. The addon (`ns.RecentSamples`) and the Python portal (`recent_samples`) do the same, and the three
were checked to give the same value for all 7,755 items of a real `Midas.lua`.

- **`flatten` on `Option`s.** `times.iter().flatten()` walks a list of `Option<i64>` and skips the `None`s, because
  an `Option` is itself something you can iterate: zero items or one. `.max()` then gives the newest time,
  as an `Option` again, since an empty list has no maximum.
- **`let ... else` once more.** `let Some(newest) = ... else { return samples.to_vec(); };` covers "no times at all"
  in one line, before the real work.
- **`matches!` with a guard.** `matches!(t, Some(t) if *t >= newest - MV_WINDOW)` is a `match` that answers yes
  or no: does `t` have this shape, and does the condition after `if` hold?
- **Slices.** `samples[samples.len().saturating_sub(3)..]` is "the last 3, or all of them if there are fewer".
  `saturating_sub` stops at 0 instead of wrapping around: `usize` can't go below zero, and `2 - 3` would panic
  in a debug build.
- **A method instead of a free function.** The callers used to write `market_value(&rec.history)`. Now they write
  `rec.market_value()`, because the method needs both `history` and `history_times` and the record has both. That
  is the case for `impl PriceRec`: the data and what you do with it stay together.

**Try it yourself**
1. Change `MV_WINDOW` to 3 days and run `cargo test prices`. Which assertion fails, and what's the new value?
2. Write `recent_samples` without `flatten`, using a `for` loop and a `let mut newest: Option<i64> = None`.
   Which do you find easier to read?
3. What would `samples[samples.len() - 3..]` do with two samples? Try it in a test with `#[should_panic]`.
