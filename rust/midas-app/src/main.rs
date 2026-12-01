//! The Midas desktop app. For now (step 5a) it opens a window showing the portal page; step 5b
//! connects the page to `midas-core` so it shows your data.

// Without this, Windows opens a console window next to the app in release builds.
// `cfg_attr(condition, attribute)` applies the attribute only when the condition is true:
// `debug_assertions` is on in debug builds, so the console stays there while developing.
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]

fn main() {
    // `generate_context!` is a macro that reads tauri.conf.json at compile time and bakes the
    // settings and the page (everything in ui/) into the program.
    tauri::Builder::default()
        .run(tauri::generate_context!())
        .expect("error while running Midas");
}
