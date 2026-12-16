//! The scan archive, `midas.sqlite`: every scan ever taken, so price history outlives the 12 scans
//! `Midas.lua` keeps. A port of `open_db` / `archive` in `tools/ingest.py` and the history part of
//! `tools/portal.py`; the file format is shared, so both tools can read the same database.
//!
//! Tables (see `docs/ARCHITECTURE.md`):
//! - `scans(id, time, realm, rows, ctx, mode)`, one row per scan, `UNIQUE(time, realm)`
//! - `prices(scan_id, item_id, min_buyout, quantity, num_auctions)`, one row per item per scan
//!
//! SQLite is a C library. The `bundled` feature of the `rusqlite` crate compiles it into our program,
//! so nothing needs installing, the same as Lua in step 2.

use std::path::{Path, PathBuf};

use rusqlite::{params, Connection, OpenFlags, OptionalExtension};

use crate::data::{HistPoint, History, ScanInfo};
use crate::prices::ah_label;
use crate::saved::MidasDb;

/// Where the archive lives if `MIDAS_DB` isn't set: `midas.sqlite` at the root of this repository
/// (next to `rust/`), the same place `tools/ingest.py` uses.
pub fn default_path() -> PathBuf {
    match std::env::var_os("MIDAS_DB") {
        Some(p) => PathBuf::from(p),
        // `env!` is filled in by the compiler: the folder of this crate's Cargo.toml (rust/midas-core).
        // Two folders up is the repository root.
        None => {
            let crate_dir = Path::new(env!("CARGO_MANIFEST_DIR"));
            let repo = crate_dir.ancestors().nth(2).unwrap_or(crate_dir);
            repo.join("midas.sqlite")
        }
    }
}

/// Create the tables if they don't exist yet, and add columns that older databases lack.
/// Same SQL as `open_db` in `tools/ingest.py`.
pub fn create_schema(con: &Connection) -> rusqlite::Result<()> {
    con.execute_batch(
        "CREATE TABLE IF NOT EXISTS scans(id INTEGER PRIMARY KEY, time INTEGER, realm TEXT, rows INTEGER,
                                          ctx TEXT, UNIQUE(time, realm));
         CREATE TABLE IF NOT EXISTS prices(scan_id INTEGER, item_id INTEGER, min_buyout REAL, quantity INTEGER,
                                           num_auctions INTEGER, PRIMARY KEY(scan_id, item_id));
         CREATE INDEX IF NOT EXISTS prices_item ON prices(item_id);
         CREATE TABLE IF NOT EXISTS ledger(key TEXT PRIMARY KEY, guid TEXT, t INTEGER, kind TEXT, item_id INTEGER,
                                           name TEXT, qty INTEGER, unit INTEGER, total INTEGER, deposit INTEGER,
                                           cut INTEGER, net INTEGER, duration INTEGER, ah TEXT, unsure INTEGER);
         CREATE TABLE IF NOT EXISTS ah_links(a TEXT, b TEXT, compared INTEGER, identical INTEGER, t INTEGER,
                                             PRIMARY KEY(a, b));",
    )?;
    let columns = column_names(con, "scans")?;
    if !columns.iter().any(|c| c == "ctx") {
        con.execute("ALTER TABLE scans ADD COLUMN ctx TEXT", [])?;
    }
    if !columns.iter().any(|c| c == "mode") {
        con.execute("ALTER TABLE scans ADD COLUMN mode TEXT DEFAULT 'full'", [])?;
    }
    Ok(())
}

fn column_names(con: &Connection, table: &str) -> rusqlite::Result<Vec<String>> {
    let mut stmt = con.prepare(&format!("PRAGMA table_info({table})"))?;
    // `query_map` runs the query and calls the closure for each row. It gives back an iterator of
    // `Result`s (any row could fail), and `collect` into `Result<Vec<_>>` stops at the first error.
    let names = stmt.query_map([], |row| row.get::<_, String>(1))?;
    names.collect()
}

/// Open the archive for writing, creating the file and tables if needed.
pub fn open(path: &Path) -> rusqlite::Result<Connection> {
    let con = Connection::open(path)?;
    create_schema(&con)?;
    Ok(con)
}

/// Open an existing archive read-only. `Ok(None)` if the file doesn't exist.
pub fn open_read_only(path: &Path) -> rusqlite::Result<Option<Connection>> {
    if !path.is_file() {
        return Ok(None);
    }
    Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY).map(Some)
}

/// Add the scans in one account's `MidasDB` that aren't in the archive yet. Returns how many were added.
/// Safe to run again and again: a scan whose time is already archived is skipped (as in `ingest.py`).
pub fn archive(con: &mut Connection, db: &MidasDb) -> rusqlite::Result<usize> {
    let server_id = db.server_id();
    // A *transaction*: every insert below becomes visible together at `commit`, or not at all if
    // something fails half-way. It's also far faster than committing each insert on its own.
    let tx = con.transaction()?;
    let mut added = 0;
    for scan in &db.scans {
        if scan.time == 0 {
            continue;
        }
        // `.optional()` turns "no row found" into `Ok(None)` instead of an error.
        let exists = tx
            .query_row("SELECT 1 FROM scans WHERE time = ?1", [scan.time], |_| {
                Ok(())
            })
            .optional()?
            .is_some();
        if exists {
            continue;
        }
        let mut realm = scan.realm.clone().unwrap_or_default();
        // Older scans carried a layer ID as the server part of the key; use the real server ID.
        if let (Some(id), Some((_, rest))) = (server_id.as_deref(), realm.split_once('|')) {
            realm = format!("{id}|{rest}");
        }
        let ctx = serde_json::to_string(&scan.ctx).unwrap_or_else(|_| "null".into());
        let mode = scan.mode.as_deref().unwrap_or("full");
        // `?1`, `?2`... are placeholders: SQLite fills them in safely, so data can never be mistaken
        // for SQL. `params!` builds the list of values.
        let inserted = tx.execute(
            "INSERT OR IGNORE INTO scans(time, realm, rows, ctx, mode) VALUES (?1, ?2, ?3, ?4, ?5)",
            params![scan.time, realm, scan.rows, ctx, mode],
        )?;
        if inserted == 0 {
            continue;
        }
        let scan_id = tx.last_insert_rowid();
        // A prepared statement is compiled once and run for every item: much faster than `execute`.
        let mut insert = tx.prepare("INSERT INTO prices VALUES (?1, ?2, ?3, ?4, ?5)")?;
        for (id, item) in &scan.items {
            insert.execute(params![scan_id, id, item.min, item.qty, item.auctions])?;
        }
        added += 1;
    }
    tx.commit()?;
    Ok(added)
}

/// Summary of what's in the archive.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct ArchiveInfo {
    pub scans: usize,
    pub prices: usize,
    pub oldest: Option<i64>,
    pub newest: Option<i64>,
}

pub fn info(con: &Connection) -> rusqlite::Result<ArchiveInfo> {
    let (scans, oldest, newest) = con.query_row(
        "SELECT COUNT(*), MIN(time), MAX(time) FROM scans",
        [],
        |r| Ok((r.get::<_, i64>(0)?, r.get(1)?, r.get(2)?)),
    )?;
    let prices: i64 = con.query_row("SELECT COUNT(*) FROM prices", [], |r| r.get(0))?;
    Ok(ArchiveInfo {
        scans: scans as usize,
        prices: prices as usize,
        oldest,
        newest,
    })
}

/// Read every archived price point into `history`, and mark every archived scan's time so the same scan
/// waiting in `Midas.lua` isn't counted twice.
pub fn load_history(con: &Connection, history: &mut History) -> rusqlite::Result<()> {
    // One row per scan, with its item count from a *subquery* (a SELECT inside a SELECT).
    let mut stmt = con.prepare(
        "SELECT s.time, s.realm, s.rows, s.mode,
                (SELECT COUNT(*) FROM prices p WHERE p.scan_id = s.id)
         FROM scans s",
    )?;
    let scans = stmt.query_map([], |r| {
        let realm: Option<String> = r.get(1)?;
        let mode: Option<String> = r.get(3)?;
        let n_items: i64 = r.get(4)?;
        Ok(ScanInfo {
            time: r.get(0)?,
            label: ah_label(realm.as_deref().unwrap_or("")).to_string(),
            key: realm,
            rows: r.get(2)?,
            mode: mode.unwrap_or_else(|| "full".into()),
            archived: true,
            n_items: n_items as usize,
        })
    })?;
    for scan in scans {
        history.add_archived_scan(scan?);
    }

    let mut stmt = con.prepare(
        "SELECT s.time, s.realm, s.mode, p.item_id, p.min_buyout, p.quantity, p.num_auctions
         FROM prices p JOIN scans s ON s.id = p.scan_id ORDER BY s.time",
    )?;
    let rows = stmt.query_map([], |r| {
        // Columns can be NULL in SQL, so the nullable ones are read as `Option`.
        let realm: Option<String> = r.get(1)?;
        let mode: Option<String> = r.get(2)?;
        let min: Option<f64> = r.get(4)?;
        Ok((
            r.get::<_, i64>(3)?,
            realm.unwrap_or_default(),
            HistPoint {
                time: r.get(0)?,
                min: min.unwrap_or(0.0),
                qty: r.get(5)?,
                auctions: r.get(6)?,
                mode: mode.unwrap_or_else(|| "full".into()),
            },
        ))
    })?;
    for row in rows {
        let (id, realm, point) = row?;
        let Ok(id) = u32::try_from(id) else { continue }; // skip IDs that don't fit (never in practice)
        history.add_point(ah_label(&realm), id, point);
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::saved::{Scan, ScanItem};

    fn scan(time: i64, realm: &str, items: &[(u32, f64)]) -> Scan {
        let mut s = Scan {
            time,
            realm: Some(realm.into()),
            rows: Some(items.len() as f64),
            mode: Some("quick".into()),
            ..Scan::default()
        };
        for &(id, min) in items {
            s.items.insert(
                id,
                ScanItem {
                    min,
                    qty: Some(3.0),
                    auctions: Some(1.0),
                },
            );
        }
        s
    }

    /// An archive in memory: same SQL, nothing written to disk.
    fn memory_db() -> Connection {
        let con = Connection::open_in_memory().unwrap();
        create_schema(&con).unwrap();
        con
    }

    fn db_with(scans: Vec<Scan>, server_id: Option<&str>) -> MidasDb {
        MidasDb {
            scans,
            server_id: server_id.map(|s| serde_json::Value::String(s.into())),
            ..MidasDb::default()
        }
    }

    #[test]
    fn archive_adds_scans_once() {
        let mut con = memory_db();
        let db = db_with(
            vec![scan(100, "6933|1|Alliance", &[(2447, 50.0), (785, 20.0)])],
            None,
        );
        assert_eq!(archive(&mut con, &db).unwrap(), 1);
        assert_eq!(
            archive(&mut con, &db).unwrap(),
            0,
            "running it again adds nothing"
        );
        let i = info(&con).unwrap();
        assert_eq!(
            (i.scans, i.prices, i.oldest, i.newest),
            (1, 2, Some(100), Some(100))
        );
    }

    #[test]
    fn archive_uses_the_real_server_id() {
        let mut con = memory_db();
        let db = db_with(
            vec![scan(100, "1234|1|Alliance", &[(2447, 50.0)])],
            Some("6933"),
        );
        archive(&mut con, &db).unwrap();
        let realm: String = con
            .query_row("SELECT realm FROM scans", [], |r| r.get(0))
            .unwrap();
        assert_eq!(realm, "6933|1|Alliance");
    }

    #[test]
    fn history_comes_back_by_label() {
        let mut con = memory_db();
        let db = db_with(
            vec![
                scan(100, "6933|1|Alliance", &[(2447, 50.0)]),
                scan(200, "Stormwind City|Alliance", &[(2447, 40.0)]), // an old-style key, same label
            ],
            None,
        );
        archive(&mut con, &db).unwrap();
        let mut h = History::default();
        load_history(&con, &mut h).unwrap();
        h.sort();
        let points = h.get("Alliance", 2447);
        assert_eq!(points.len(), 2);
        assert_eq!((points[0].time, points[0].min), (100, 50.0));
        assert_eq!(points[1].qty, Some(3.0));
        assert!(h.has_scan(200));
    }

    #[test]
    fn archived_scans_without_items_still_count_as_seen() {
        // An empty scan in the archive must still stop the same scan in Midas.lua from being added twice.
        let mut con = memory_db();
        archive(
            &mut con,
            &db_with(vec![scan(300, "6933|1|Alliance", &[])], None),
        )
        .unwrap();
        let mut h = History::default();
        load_history(&con, &mut h).unwrap();
        assert!(h.has_scan(300));
    }

    #[test]
    fn archived_scans_are_listed_with_their_item_counts() {
        let mut con = memory_db();
        let db = db_with(
            vec![scan(100, "6933|1|Alliance", &[(2447, 50.0), (785, 20.0)])],
            None,
        );
        archive(&mut con, &db).unwrap();
        let mut h = History::default();
        load_history(&con, &mut h).unwrap();
        let s = &h.scans[&100];
        assert!(s.archived);
        assert_eq!(
            (s.n_items, s.rows, s.mode.as_str()),
            (2, Some(2.0), "quick")
        );
        assert_eq!(s.label, "Alliance");
    }

    #[test]
    fn old_databases_get_the_new_columns() {
        let con = Connection::open_in_memory().unwrap();
        con.execute_batch(
            "CREATE TABLE scans(id INTEGER PRIMARY KEY, time INTEGER, realm TEXT, rows INTEGER)",
        )
        .unwrap();
        create_schema(&con).unwrap();
        let cols = column_names(&con, "scans").unwrap();
        assert!(cols.contains(&"ctx".to_string()) && cols.contains(&"mode".to_string()));
    }

    #[test]
    fn read_only_open_of_a_missing_file_is_none() {
        assert!(open_read_only(Path::new("definitely/not/here.sqlite"))
            .unwrap()
            .is_none());
    }
}
