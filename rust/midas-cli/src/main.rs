//! The `midas` command. Run `midas --help` (or `midas search --help`) for the full list of options.
//!
//! ```text
//! midas stats                          summary of every account's Midas.lua (finds the game via WOW_DIR)
//! midas stats <path>                   summary of one SavedVariables file
//! midas search herb mv>5g              search, same language as the Prices tab and the portal
//! midas search g:herbs --sort mv --desc
//! midas archive                        add new scans from Midas.lua to midas.sqlite (like tools/ingest.py)
//! midas sync                           show how a price sync between accounts would change each file
//! midas sync --write                   do it (only with the game closed; each file is backed up first)
//! ```
//! `--db <path>` picks the scan archive for any command (default: MIDAS_DB, or midas.sqlite in the repo).

use std::path::{Path, PathBuf};
use std::process::ExitCode;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

// `clap` reads the command line for us. We describe the commands as Rust types, and
// `#[derive(Parser)]` writes the parsing code, the error messages and `--help` from them.
use clap::{Parser, Subcommand, ValueEnum};

// `use` brings names from another crate or module into scope, so we can write `load_file`
// instead of `midas_core::saved::load_file`. (Cargo turns the `-` in `midas-core` into `_`.)
use midas_core::archive;
use midas_core::data::{self, ArchiveMode, Data, LoadReport, SortKey};
use midas_core::prices::ah_label;
use midas_core::saved::{self, GroupEntry, MidasDb};
use midas_core::sync;

/// Look at Midas data from the terminal.
// The `///` doc comments become the help text, and each field becomes an option or argument.
#[derive(Parser)]
#[command(name = "midas", version)]
struct Cli {
    /// The scan archive (default: MIDAS_DB, or midas.sqlite at the root of the repo).
    // `global = true`: the option is accepted before or after the subcommand.
    #[arg(long, global = true)]
    db: Option<PathBuf>,
    #[command(subcommand)]
    command: Command,
}

/// The subcommands. Each enum variant is one command, and its fields are that command's options.
#[derive(Subcommand)]
enum Command {
    /// Summary of what's in the saved data.
    Stats {
        /// A Midas.lua file (default: every account's file under WOW_DIR).
        path: Option<PathBuf>,
    },
    /// Search the price data. Example: midas search herb mv>5g qty>100
    Search {
        /// The query, in the Midas search language. Quote it in PowerShell if it has < or >:
        /// midas search "mv>5g herb"
        query: Vec<String>,
        /// Which auction house (default: the one used last).
        #[arg(long)]
        ah: Option<String>,
        /// Sort by this column.
        #[arg(long, value_enum, default_value_t = SortArg::Name)]
        sort: SortArg,
        /// Biggest first.
        #[arg(long)]
        desc: bool,
        /// Show at most this many rows.
        #[arg(long, default_value_t = 50)]
        limit: usize,
        /// A Midas.lua file (default: every account's file under WOW_DIR).
        #[arg(long)]
        file: Option<PathBuf>,
        /// Tab-separated output for scripts: id, min, mv, qty, seen, trend (raw numbers, copper).
        #[arg(long)]
        tsv: bool,
    },
    /// Add the scans waiting in Midas.lua to the scan archive (safe to run any time; like tools/ingest.py).
    Archive {
        /// A Midas.lua file (default: every account's file under WOW_DIR).
        path: Option<PathBuf>,
    },
    /// Share price history between accounts on the same auction house. Without --write it only shows what
    /// would change.
    Sync {
        /// Write the merged prices into every account's Midas.lua (the game must be closed).
        #[arg(long)]
        write: bool,
    },
}

/// The `--sort` choices. `ValueEnum` lets clap accept them by name and list them in `--help`.
#[derive(Clone, Copy, ValueEnum)]
enum SortArg {
    Name,
    Min,
    Mv,
    Qty,
    Seen,
    Trend,
    Id,
}

// `From` again (as in Lesson 2): how to turn the command-line choice into the core library's type.
// Implementing it also gives us `.into()` for free.
impl From<SortArg> for SortKey {
    fn from(s: SortArg) -> SortKey {
        match s {
            SortArg::Name => SortKey::Name,
            SortArg::Min => SortKey::Min,
            SortArg::Mv => SortKey::Mv,
            SortArg::Qty => SortKey::Qty,
            SortArg::Seen => SortKey::Seen,
            SortArg::Trend => SortKey::Trend,
            SortArg::Id => SortKey::Id,
        }
    }
}

/// The program starts here. Returning `ExitCode` lets us tell the shell whether it worked
/// (0 = success), which scripts can check.
fn main() -> ExitCode {
    // `Cli::parse()` reads the real command line. On a mistake (unknown option, bad --sort value) it
    // prints a helpful message and exits, so the code below only ever sees valid input.
    let cli = Cli::parse();
    let db_path = cli.db.unwrap_or_else(archive::default_path);
    match cli.command {
        Command::Stats { path } => stats(&files_or_default(path), &db_path),
        Command::Archive { path } => archive_scans(&files_or_default(path), &db_path),
        Command::Sync { write } => sync_prices(write, &db_path),
        Command::Search {
            query,
            ah,
            sort,
            desc,
            limit,
            file,
            tsv,
        } => search(
            &query.join(" "),
            ah.as_deref(),
            SearchOptions {
                sort: sort.into(),
                desc,
                limit,
                tsv,
            },
            &files_or_default(file),
            &db_path,
        ),
    }
}

/// The one file given on the command line, or every account's file.
fn files_or_default(path: Option<PathBuf>) -> Vec<PathBuf> {
    match path {
        Some(p) => vec![p],
        None => saved::saved_files(&saved::wow_dir()),
    }
}

/// Load the saved files and the archive, print any warnings, and build the searchable data.
/// `None` when no SavedVariables file could be loaded at all.
fn load(files: &[PathBuf], db_path: &Path, mode: ArchiveMode) -> Option<(Data, LoadReport)> {
    let (data, report) = data::load(files, db_path, mode, unix_now());
    for w in &report.warnings {
        eprintln!("note: {w}");
    }
    if report.files_loaded == 0 {
        return None;
    }
    Some((data, report))
}

/// `midas archive`: add new scans to the archive and say what's in it now.
fn archive_scans(files: &[PathBuf], db_path: &Path) -> ExitCode {
    let Some((_, report)) = load(files, db_path, ArchiveMode::AddNewScans) else {
        return ExitCode::FAILURE;
    };
    println!(
        "added {} new scan(s) to {}",
        report.archived,
        db_path.display()
    );
    if let Some(info) = report.archive {
        print_archive_info(&info, unix_now());
    }
    ExitCode::SUCCESS
}

fn print_archive_info(info: &archive::ArchiveInfo, now: i64) {
    println!(
        "  archive: {} scans, {} item prices, oldest {}, newest {}",
        info.scans,
        info.prices,
        ago(info.oldest, now),
        ago(info.newest, now)
    );
}

/// How to show search results (grouped in a struct so `search` doesn't need a long argument list).
struct SearchOptions {
    sort: SortKey,
    desc: bool,
    limit: usize,
    tsv: bool,
}

fn search(
    text: &str,
    ah: Option<&str>,
    opts: SearchOptions,
    files: &[PathBuf],
    db_path: &Path,
) -> ExitCode {
    // Searching never writes: run `midas archive` to add new scans.
    let Some((data, _)) = load(files, db_path, ArchiveMode::ReadOnly) else {
        return ExitCode::FAILURE;
    };
    let now = unix_now();
    let result = data.search(text, ah, opts.sort, opts.desc, opts.limit, now);
    for w in &result.warnings {
        eprintln!("note: {w}");
    }
    if opts.tsv {
        println!("# total\t{}", result.total);
        for r in &result.rows {
            let trend = r.trend.map_or(String::new(), |t| format!("{t:.4}"));
            println!(
                "{}\t{}\t{}\t{}\t{}\t{trend}",
                r.id, r.min, r.mv, r.qty, r.seen
            );
        }
        return ExitCode::SUCCESS;
    }
    let ah_name = result.ah.as_deref().map_or("-", ah_label);
    println!(
        "{} match{} on {ah_name} (showing {})",
        result.total,
        if result.total == 1 { "" } else { "es" },
        result.rows.len()
    );
    if result.rows.is_empty() {
        return ExitCode::SUCCESS;
    }
    // `{:<34}` pads to 34 characters, left-aligned; `{:>12}` right-aligns in 12.
    println!(
        "{:<34} {:>7} {:>12} {:>12} {:>7} {:>8} {:>7}",
        "Item", "ID", "Lowest", "Market", "Qty", "Seen", "7d"
    );
    for r in &result.rows {
        let name = r.name.clone().unwrap_or_else(|| format!("item {}", r.id));
        println!(
            "{:<34} {:>7} {:>12} {:>12} {:>7} {:>8} {:>7}",
            truncate(&name, 34),
            r.id,
            money(r.min),
            money(r.mv),
            r.qty,
            ago_short(r.seen, now),
            r.trend.map_or("-".to_string(), |t| format!("{t:+.0}%")),
        );
    }
    ExitCode::SUCCESS
}

/// Copper as "12g 34s", "5s 20c" or "80c" ("-" for zero, which means unknown).
fn money(copper: f64) -> String {
    let c = copper.round() as i64;
    if c <= 0 {
        return "-".into();
    }
    let (g, s, cc) = (c / 10000, (c % 10000) / 100, c % 100);
    if g > 0 {
        format!("{g}g {s:02}s")
    } else if s > 0 {
        format!("{s}s {cc:02}c")
    } else {
        format!("{cc}c")
    }
}

/// At most `max` characters, with "…" when cut. (Counts characters, not bytes, so names with
/// accents are never cut in the middle of a letter.)
fn truncate(text: &str, max: usize) -> String {
    if text.chars().count() <= max {
        text.to_string()
    } else {
        let cut: String = text.chars().take(max - 1).collect();
        format!("{cut}…")
    }
}

/// "5m", "3h", "2d" (or "-" if never seen).
fn ago_short(time: i64, now: i64) -> String {
    if time == 0 {
        return "-".into();
    }
    ago(Some(time), now).trim_end_matches(" ago").to_string()
}

/// Load each file and print a summary. Fails if no file could be loaded.
fn stats(files: &[PathBuf], db_path: &Path) -> ExitCode {
    // The archive first. `match` with a nested pattern: `Ok(Some(con))` only matches when opening
    // worked *and* the file existed.
    match archive::open_read_only(db_path) {
        Ok(Some(con)) => match archive::info(&con) {
            Ok(info) => {
                println!("{}", db_path.display());
                print_archive_info(&info, unix_now());
            }
            Err(e) => eprintln!("error reading {}: {e}", db_path.display()),
        },
        Ok(None) => println!(
            "no scan archive at {} yet (midas archive creates it)",
            db_path.display()
        ),
        Err(e) => eprintln!("error opening {}: {e}", db_path.display()),
    }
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

/// `midas sync`: which AH keys are one auction house, and what each account's file gains.
fn sync_prices(write: bool, db_path: &Path) -> ExitCode {
    let files = saved::saved_files(&saved::wow_dir());
    if files.len() < 2 {
        eprintln!(
            "found {} Midas.lua file(s): a sync needs two accounts",
            files.len()
        );
        return ExitCode::FAILURE;
    }
    // Links found by earlier syncs live in the archive, so they hold even when today's scans can't show them.
    let con = match archive::open(db_path) {
        Ok(c) => c,
        Err(e) => {
            eprintln!("error: {}: {e}", db_path.display());
            return ExitCode::FAILURE;
        }
    };
    let known = sync::known_links(&con).unwrap_or_default();
    let report = match sync::sync(&files, unix_now(), write, &known) {
        Ok(r) => r,
        Err(e) => {
            eprintln!("error: {e}");
            return ExitCode::FAILURE;
        }
    };
    if let Err(e) = sync::remember_links(&con, &report.links, unix_now()) {
        eprintln!(
            "warning: couldn't store the links in {}: {e}",
            db_path.display()
        );
    }
    for l in &report.links {
        println!(
            "{} and {}: {} of {} items had the same lowest price -> {}",
            l.a,
            l.b,
            l.identical,
            l.compared,
            if l.remembered {
                "one auction house (seen to match by an earlier sync)"
            } else if l.same {
                "one auction house"
            } else if l.compared < sync::MIN_COMPARED {
                "kept apart: too few items to tell (scan on both within an hour of each other, then sync)"
            } else {
                "kept apart"
            }
        );
    }
    for f in &report.files {
        println!("{} ({})", f.account, f.path.display());
        for k in &f.keys {
            let from = if k.from.len() > 1 {
                format!(" with {}", k.from.join(" + "))
            } else {
                String::new()
            };
            println!(
                "  {}{from}: {} -> {} items ({} new, {} updated)",
                k.key, k.before, k.after, k.added, k.updated
            );
        }
        println!(
            "  names: {} added; vendor prices: {} changed",
            f.names_added, f.vendor_changed
        );
    }
    if report.written {
        println!("Written. Backups:");
        for b in &report.backups {
            println!("  {}", b.display());
        }
    } else {
        println!("Nothing written. Quit the game, then run: midas sync --write");
    }
    ExitCode::SUCCESS
}
