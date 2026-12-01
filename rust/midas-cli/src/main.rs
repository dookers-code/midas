//! The `midas` command. Run `midas --help` (or `midas search --help`) for the full list of options.
//!
//! ```text
//! midas stats                          summary of every account's Midas.lua (finds the game via WOW_DIR)
//! midas stats <path>                   summary of one SavedVariables file
//! midas search herb mv>5g              search, same language as the Prices tab and the portal
//! midas search g:herbs --sort mv --desc
//! ```

use std::path::PathBuf;
use std::process::ExitCode;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

// `clap` reads the command line for us. We describe the commands as Rust types, and
// `#[derive(Parser)]` writes the parsing code, the error messages and `--help` from them.
use clap::{Parser, Subcommand, ValueEnum};

// `use` brings names from another crate or module into scope, so we can write `load_file`
// instead of `midas_core::saved::load_file`. (Cargo turns the `-` in `midas-core` into `_`.)
use midas_core::data::{Data, SortKey};
use midas_core::prices::ah_label;
use midas_core::saved::{self, GroupEntry, MidasDb};

/// Look at Midas data from the terminal.
// The `///` doc comments become the help text, and each field becomes an option or argument.
#[derive(Parser)]
#[command(name = "midas", version)]
struct Cli {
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
    match cli.command {
        Command::Stats { path } => stats(&files_or_default(path)),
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

/// Load every file (reporting the ones that fail) and build the searchable data.
fn load(files: &[PathBuf]) -> Option<Data> {
    if files.is_empty() {
        eprintln!(
            "No Midas.lua found under {}. /reload in game, or set WOW_DIR.",
            saved::wow_dir().display()
        );
        return None;
    }
    let mut dbs = Vec::new();
    for path in files {
        match saved::load_file(path) {
            Ok(db) => dbs.push(db),
            Err(e) => eprintln!("error: {e}"),
        }
    }
    if dbs.is_empty() {
        return None;
    }
    Some(Data::from_saved(dbs, unix_now()))
}

/// How to show search results (grouped in a struct so `search` doesn't need a long argument list).
struct SearchOptions {
    sort: SortKey,
    desc: bool,
    limit: usize,
    tsv: bool,
}

fn search(text: &str, ah: Option<&str>, opts: SearchOptions, files: &[PathBuf]) -> ExitCode {
    let Some(data) = load(files) else {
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
