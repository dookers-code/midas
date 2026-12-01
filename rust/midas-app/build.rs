//! Runs before the app is compiled. It copies the portal page in, then lets Tauri do its own setup
//! (embedding the icon into the .exe, reading tauri.conf.json, generating permission files).
//!
//! The page has one home, `tools/portal.html`, which the Python portal also serves. Copying it into
//! `ui/` (ignored by git) means both front ends always show the same page.

use std::fs;
use std::path::Path;

fn main() {
    let page = Path::new("../../tools/portal.html");
    fs::create_dir_all("ui").expect("create ui/");
    fs::copy(page, "ui/index.html").expect("copy tools/portal.html to ui/index.html");
    // Tell Cargo to run this script again whenever the page changes.
    println!("cargo:rerun-if-changed=../../tools/portal.html");

    tauri_build::build();
}
