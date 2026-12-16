//! The Midas desktop app: the portal page in a native window. The page asks for data with Tauri
//! *commands* (the functions marked `#[tauri::command]` below) instead of the Python portal's
//! `/api/...` web addresses, and each command answers from `midas-core`. A watcher thread reloads
//! when the game writes Midas.lua and sends the page an *event* so it redraws by itself.

// Without this, Windows opens a console window next to the app in release builds.
// `cfg_attr(condition, attribute)` applies the attribute only when the condition is true:
// `debug_assertions` is on in debug builds, so the console stays there while developing.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::sync::{Mutex, MutexGuard};
use std::time::Duration;

use midas_core::chars::{CharsView, WhereRow};
use midas_core::crafting::{CraftChar, QueueView, RecipeRow};
use midas_core::data::{ArchiveMode, ScanInfo, SearchResult};
use midas_core::ledger::LedgerView;
use midas_core::portal::{
    self, GroupsView, ItemView, ItemWeek, Logs, Portal, StateView, TimingView,
};
use midas_core::sync::{self, SyncRun};
use midas_core::{archive, saved};
// `Emitter` and `Manager` are traits: importing them is what makes `app.emit(...)` and `app.state()`
// available as methods. (A trait's methods can only be called where the trait is in scope.)
use tauri::{AppHandle, Emitter, Manager, State};

// ------------------------------------------------------------------------------------------------
// Shared state
//
// Tauri can run several commands at once, each on its own thread. They all need the same `Portal`,
// and Rust won't let two threads change one value unless something keeps them from doing it at the
// same moment. A `Mutex` (mutual exclusion) is that something: `lock()` waits until no other thread
// holds it, then hands out a guard. Only the guard can reach the data, and the lock opens again
// when the guard goes out of scope.
//
// `app.manage(...)` below gives Tauri the `Mutex<Portal>`. Any command that takes a
// `State<'_, Mutex<Portal>>` argument gets a shared reference to it.
// ------------------------------------------------------------------------------------------------

type Shared = Mutex<Portal>;

/// Take the lock. It only fails if another command panicked while holding it ("poisoned"); then the page
/// gets an error message instead of the whole app stopping.
fn lock<'a>(portal: &'a State<'_, Shared>) -> Result<MutexGuard<'a, Portal>, String> {
    portal
        .lock()
        .map_err(|_| "Midas hit an internal error; restart the app".to_string())
}

// Commands. Each one answers one of the page's questions. The page calls them with
// `invoke("search", { q: "peace", sort: "name" })`; Tauri turns the JSON fields into the arguments
// with serde, and turns the return value into JSON for the page. `Result<_, String>`: an `Err` reaches
// the page as a rejected promise with that message.
//
// They are `async` so Tauri runs them on a background thread pool instead of the window's own thread.
// Reading a big Midas.lua takes seconds, and the window would freeze for that long otherwise.

#[tauri::command]
async fn state(portal: State<'_, Shared>) -> Result<StateView, String> {
    Ok(lock(&portal)?.current().state(portal::now()))
}

/// `Option<...>` arguments may be missing or `null` on the page's side.
#[tauri::command]
async fn search(
    portal: State<'_, Shared>,
    q: Option<String>,
    ah: Option<String>,
    sort: Option<String>,
    desc: Option<i64>,
    limit: Option<usize>,
) -> Result<SearchResult, String> {
    let mut p = lock(&portal)?;
    Ok(p.current().search(
        q.as_deref().unwrap_or(""),
        ah.as_deref(),
        sort.as_deref().unwrap_or("name"),
        desc == Some(1),
        limit.unwrap_or(200),
        portal::now(),
    ))
}

#[tauri::command]
async fn item(portal: State<'_, Shared>, id: u32) -> Result<ItemView, String> {
    Ok(lock(&portal)?.current().item(id, portal::now()))
}

#[tauri::command]
async fn groups(portal: State<'_, Shared>, ah: Option<String>) -> Result<GroupsView, String> {
    Ok(lock(&portal)?
        .current()
        .groups(ah.as_deref(), portal::now()))
}

#[tauri::command]
async fn scans(portal: State<'_, Shared>) -> Result<Vec<ScanInfo>, String> {
    Ok(lock(&portal)?.current().scans())
}

#[tauri::command]
async fn logs(portal: State<'_, Shared>) -> Result<Logs, String> {
    Ok(lock(&portal)?.current().logs())
}

#[tauri::command]
async fn chars(portal: State<'_, Shared>) -> Result<CharsView, String> {
    Ok(lock(&portal)?.current().chars())
}

#[tauri::command]
async fn crafting(portal: State<'_, Shared>) -> Result<Vec<CraftChar>, String> {
    Ok(lock(&portal)?.current().crafting())
}

/// Optional arguments arrive as `Option`: the page may leave them out.
#[tauri::command]
async fn recipes(
    portal: State<'_, Shared>,
    guid: String,
    prof: Option<String>,
    all: Option<bool>,
    sort: Option<String>,
    desc: Option<bool>,
) -> Result<Vec<RecipeRow>, String> {
    Ok(lock(&portal)?.current().recipes(
        &guid,
        prof.as_deref().filter(|p| !p.is_empty()),
        all.unwrap_or(false),
        sort.as_deref().unwrap_or("now"),
        desc.unwrap_or(true),
        portal::now() as i64,
    ))
}

#[tauri::command]
async fn craft_queue(portal: State<'_, Shared>, guid: String) -> Result<QueueView, String> {
    Ok(lock(&portal)?
        .current()
        .craft_queue(&guid, portal::now() as i64))
}

#[tauri::command]
async fn ledger(portal: State<'_, Shared>) -> Result<LedgerView, String> {
    Ok(lock(&portal)?.current().ledger())
}

/// Best day to buy and sell. `offset` is the page's time zone in seconds east of UTC, so weekdays are yours.
#[tauri::command]
async fn timing(
    portal: State<'_, Shared>,
    ah: Option<String>,
    offset: Option<i64>,
    limit: Option<usize>,
) -> Result<TimingView, String> {
    Ok(lock(&portal)?
        .current()
        .timing(ah.as_deref(), offset.unwrap_or(0), limit.unwrap_or(100)))
}

#[tauri::command]
async fn item_week(
    portal: State<'_, Shared>,
    id: u32,
    offset: Option<i64>,
) -> Result<Vec<ItemWeek>, String> {
    Ok(lock(&portal)?.current().item_week(id, offset.unwrap_or(0)))
}

/// "Where is it?" (`where` is a Rust keyword, hence the name).
#[tauri::command]
async fn holdings(
    portal: State<'_, Shared>,
    q: Option<String>,
    limit: Option<usize>,
) -> Result<Vec<WhereRow>, String> {
    Ok(lock(&portal)?
        .current()
        .holdings(q.as_deref().unwrap_or(""), limit.unwrap_or(100)))
}

#[tauri::command]
async fn reload(portal: State<'_, Shared>) -> Result<StateView, String> {
    Ok(lock(&portal)?.reload().state(portal::now()))
}

/// The Sync box on the Scans page: what a price sync between the accounts would change (`write: false`), or
/// do it (`write: true`, refused while the game runs). The same as `midas sync [--write]`.
///
/// A sync reads every account's Midas.lua, which takes a second or two. Holding the lock all that time
/// would stall every other command, so this copies the two paths out and lets the guard go first.
/// `to_path_buf()` makes an owned copy: the `&Path`s borrow from the `Portal`, and a borrow can't
/// outlive the guard it came through.
#[tauri::command]
async fn sync_accounts(portal: State<'_, Shared>, write: bool) -> Result<SyncRun, String> {
    let (wow, db) = {
        let p = lock(&portal)?;
        let (wow, db) = p.paths();
        (wow.to_path_buf(), db.to_path_buf())
    }; // the guard `p` ends here, at the end of the block: unlocked
    sync::run_all(&wow, &db, portal::now() as i64, write)
    // After a write the files have changed, so the watcher reloads them and tells the page within 2 seconds.
}

/// The event the page listens for: "the data changed, draw again".
const DATA_CHANGED: &str = "data-changed";

/// How often the watcher looks at the files' times. Checking is a couple of `stat` calls, so this costs nothing.
const WATCH_EVERY: Duration = Duration::from_secs(2);

/// Runs on its own thread for as long as the app is open. When the game writes Midas.lua (`/reload`,
/// logout), load it right away (archiving new scans) and tell the page, so it redraws without a click.
fn watch(app: AppHandle) {
    loop {
        std::thread::sleep(WATCH_EVERY);
        // `app.state()` finds the value given to `.manage()`, by its type.
        let portal = app.state::<Shared>();
        let Ok(mut p) = portal.lock() else {
            return; // poisoned: something already went badly wrong, stop watching
        };
        if p.files_changed() {
            p.current(); // load now, so the page's requests after the event are instant
                         // `drop` ends the guard's life early: unlock *before* telling the page, because the page
                         // will immediately call commands that need the lock.
            drop(p);
            // `emit` sends an event to every window. `()` is the "nothing" value: the event carries no data.
            if let Err(e) = app.emit(DATA_CHANGED, ()) {
                eprintln!("could not tell the page about new data: {e}");
            }
        }
    }
}

fn main() {
    // Same places as the `midas` command: WOW_DIR / MIDAS_DB if set, otherwise the defaults.
    // New scans in Midas.lua are added to the archive on every load, like `midas archive` and the
    // Python portal. Let only one program write to a given midas.sqlite.
    let portal = Portal::new(
        saved::wow_dir(),
        archive::default_path(),
        ArchiveMode::AddNewScans,
    );

    tauri::Builder::default()
        .manage(Mutex::new(portal))
        // `setup` runs once, after the app starts and before the window shows.
        .setup(|app| {
            // `std::thread::spawn` starts a new thread running the closure. `move` makes the closure
            // take ownership of `handle`: the thread may outlive this function, so it can't borrow
            // anything from here. An `AppHandle` is cheap to clone and is `Send`, so it may cross over.
            let handle = app.handle().clone();
            std::thread::spawn(move || watch(handle));
            Ok(())
        })
        // `generate_handler!` lists the commands the page may call by name.
        .invoke_handler(tauri::generate_handler![
            state,
            search,
            item,
            groups,
            scans,
            logs,
            chars,
            holdings,
            crafting,
            recipes,
            craft_queue,
            ledger,
            timing,
            item_week,
            sync_accounts,
            reload
        ])
        // `generate_context!` is a macro that reads tauri.conf.json at compile time and bakes the
        // settings and the page (everything in ui/) into the program.
        .run(tauri::generate_context!())
        .expect("error while running Midas");
}
