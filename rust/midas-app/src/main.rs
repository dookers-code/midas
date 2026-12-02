//! The Midas desktop app: the portal page in a native window. The page asks for data with Tauri
//! *commands* (the functions marked `#[tauri::command]` below) instead of the Python portal's
//! `/api/...` web addresses, and each command answers from `midas-core`.

// Without this, Windows opens a console window next to the app in release builds.
// `cfg_attr(condition, attribute)` applies the attribute only when the condition is true:
// `debug_assertions` is on in debug builds, so the console stays there while developing.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

use std::sync::{Mutex, MutexGuard};

use midas_core::data::{ArchiveMode, ScanInfo, SearchResult};
use midas_core::portal::{self, GroupsView, ItemView, Logs, Portal, StateView};
use midas_core::{archive, saved};
use tauri::State;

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
async fn reload(portal: State<'_, Shared>) -> Result<StateView, String> {
    Ok(lock(&portal)?.reload().state(portal::now()))
}

fn main() {
    // Same places as the `midas` command: WOW_DIR / MIDAS_DB if set, otherwise the defaults.
    // Read-only for now: the app shows the archive but doesn't add scans to it yet.
    let portal = Portal::new(
        saved::wow_dir(),
        archive::default_path(),
        ArchiveMode::ReadOnly,
    );

    tauri::Builder::default()
        .manage(Mutex::new(portal))
        // `generate_handler!` lists the commands the page may call by name.
        .invoke_handler(tauri::generate_handler![
            state, search, item, groups, scans, logs, reload
        ])
        // `generate_context!` is a macro that reads tauri.conf.json at compile time and bakes the
        // settings and the page (everything in ui/) into the program.
        .run(tauri::generate_context!())
        .expect("error while running Midas");
}
