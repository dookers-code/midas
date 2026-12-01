//! The `midas` command.
//!
//! ```text
//! midas stats                 summary of every account's Midas.lua (finds the game via WOW_DIR)
//! midas stats <path>          summary of one SavedVariables file
//! ```
//! More commands (`search`, ...) come in later steps.

use std::path::PathBuf;
use std::process::ExitCode;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

// `use` brings names from another crate or module into scope, so we can write `load_file`
// instead of `midas_core::saved::load_file`. (Cargo turns the `-` in `midas-core` into `_`.)
use midas_core::prices::ah_label;
use midas_core::saved::{self, GroupEntry, MidasDb};

/// The program starts here. Returning `ExitCode` lets us tell the shell whether it worked
/// (0 = success), which scripts can check.
fn main() -> ExitCode {
    // The command-line words, skipping the first one (the program's own name).
    let args: Vec<String> = std::env::args().skip(1).collect();

    // `match` on a slice pattern: compare the shape of the argument list. `.as_slice()` gives a
    // `&[String]`, and each arm describes one possible shape. `[cmd, path]` binds both words.
    match args.as_slice() {
        [cmd] if cmd == "stats" => stats(&saved::saved_files(&saved::wow_dir())),
        [cmd, path] if cmd == "stats" => stats(&[PathBuf::from(path)]),
        _ => {
            eprintln!("usage: midas stats [path/to/Midas.lua]");
            ExitCode::FAILURE
        }
    }
}

/// Load each file and print a summary. Fails if no file could be loaded.
fn stats(files: &[PathBuf]) -> ExitCode {
    if files.is_empty() {
        eprintln!(
            "No Midas.lua found under {}. /reload in game, or set WOW_DIR.",
            saved::wow_dir().display()
        );
        return ExitCode::FAILURE;
    }
    let mut loaded = 0;
    for path in files {
        let started = Instant::now();
        // `match` on a `Result`: one arm for success, one for failure. Unlike `?`, this lets us
        // print the error and carry on with the next file.
        match saved::load_file(path) {
            Ok(db) => {
                println!("{}", path.display());
                println!("  loaded in {:.2}s", started.elapsed().as_secs_f64());
                print_summary(&db);
                loaded += 1;
            }
            Err(e) => eprintln!("error: {e}"),
        }
    }
    if loaded > 0 {
        ExitCode::SUCCESS
    } else {
        ExitCode::FAILURE
    }
}

fn print_summary(db: &MidasDb) {
    let now = unix_now();
    println!("  item names: {}", db.names.len());

    // HashMaps have no order, so collect the AH keys and sort them for stable output.
    let mut ahs: Vec<&String> = db.prices.keys().collect();
    ahs.sort();
    for key in ahs {
        let active = if db.active_ah.as_ref() == Some(key) {
            " (active)"
        } else {
            ""
        };
        let listings = db.listings.get(key).map_or(0, |l| l.len());
        println!(
            "  AH {} [{key}]{active}: {} prices, {listings} listing ladders",
            ah_label(key),
            db.prices[key].len(),
        );
        if let Some(last) = db.last_scan.get(key) {
            // `if let`: run the block only if the value matches (here: there is a last-scan record).
            println!(
                "    last full scan {}, last quick scan {}",
                ago(last.full, now),
                ago(last.quick, now)
            );
        }
    }

    println!("  scans waiting to be archived: {}", db.scans.len());
    if let Some(newest) = db.scans.iter().max_by_key(|s| s.time) {
        println!(
            "    newest: {} scan, {} items, {}",
            newest.mode.as_deref().unwrap_or("full"),
            newest.items.len(),
            ago(Some(newest.time), now)
        );
    }

    println!("  groups: {}", db.groups.len());
    for g in &db.groups {
        // Count each kind of entry by matching on the enum variants.
        let items = g
            .entries
            .iter()
            .filter(|e| matches!(e, GroupEntry::Item { .. }))
            .count();
        let queries: Vec<&str> = g
            .entries
            .iter()
            .filter_map(|e| match e {
                GroupEntry::Query { text } => Some(text.as_str()),
                _ => None,
            })
            .collect();
        print!("    {}: {items} items", g.name);
        if !queries.is_empty() {
            print!(", saved searches: {}", queries.join(" | "));
        }
        println!();
    }

    println!(
        "  log lines: {} general, {} posting, {} shopping",
        db.log.len(),
        db.post_log.len(),
        db.shop_log.len()
    );
}

/// The current time in Unix seconds.
fn unix_now() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs() as i64)
}

/// "3h ago", "2d ago", or "never".
fn ago(time: Option<i64>, now: i64) -> String {
    let Some(t) = time else {
        return "never".to_string();
    };
    let secs = (now - t).max(0);
    if secs < 3600 {
        format!("{}m ago", secs / 60)
    } else if secs < 2 * 86400 {
        format!("{}h ago", secs / 3600)
    } else {
        format!("{}d ago", secs / 86400)
    }
}
