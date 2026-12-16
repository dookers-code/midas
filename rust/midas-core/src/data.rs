//! Everything the portal shows, built from the saved data: one searchable [`Row`] per item and AH, price
//! history per item, and the search itself. A port of the `Data` class in `tools/portal.py`.
//!
//! History comes from the scan archive (`midas.sqlite`, see [`crate::archive`]) plus the scans still
//! waiting in `Midas.lua`.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};

use serde::Serialize;

use crate::archive::{self, ArchiveInfo};
use crate::ledger;
use crate::prices::{ah_label, market_value, trend, PricePoint, TREND_DAYS};
use crate::query::{self, Row};
use crate::saved::{self, Group, GroupEntry, ItemId, MidasDb, Scan};

/// One item's numbers in one scan.
#[derive(Debug, Clone, PartialEq)]
pub struct HistPoint {
    pub time: i64,
    pub min: f64,
    pub qty: Option<f64>,
    pub auctions: Option<f64>,
    pub mode: String,
}

/// One scan as the Scans page lists it: from the archive, or still waiting in `Midas.lua`.
///
/// `Serialize` is the other half of serde: it turns the struct *into* JSON (step 2 used `Deserialize`
/// to read Lua tables). Field names become JSON keys, so these match what `portal.html` reads.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct ScanInfo {
    pub time: i64,
    /// The AH key, exactly as stored.
    pub key: Option<String>,
    pub label: String,
    /// How many rows the game returned.
    pub rows: Option<f64>,
    pub mode: String,
    /// Is it in `midas.sqlite` yet?
    pub archived: bool,
    /// How many items it priced.
    pub n_items: usize,
}

/// Scan history per item, keyed by (AH label, item). The label is the last part of the AH key
/// (`Alliance`, `Horde`, `Neutral`), so scans saved under older key formats still line up.
#[derive(Debug, Default)]
pub struct History {
    pub points: HashMap<(String, ItemId), Vec<HistPoint>>,
    /// Every scan by time, archived or not (`BTreeMap`: kept sorted, oldest first).
    pub scans: BTreeMap<i64, ScanInfo>,
    /// Times of the scans already added, so the same scan is never counted twice.
    seen_scans: HashSet<i64>,
}

impl History {
    /// Has a scan with this timestamp been added?
    pub fn has_scan(&self, time: i64) -> bool {
        self.seen_scans.contains(&time)
    }

    /// Add one scan's items. Skipped if a scan with the same time is already in (as in the Python portal).
    pub fn add_scan(&mut self, scan: &Scan) {
        if scan.time == 0 || !self.seen_scans.insert(scan.time) {
            return; // `insert` returns false when the time was already there
        }
        let label = ah_label(scan.realm.as_deref().unwrap_or("")).to_string();
        let mode = scan.mode.clone().unwrap_or_else(|| "full".to_string());
        self.scans.insert(
            scan.time,
            ScanInfo {
                time: scan.time,
                key: scan.realm.clone(),
                label: label.clone(),
                rows: scan.rows,
                mode: mode.clone(),
                archived: false,
                n_items: scan.items.len(),
            },
        );
        for (&id, item) in &scan.items {
            // `entry(...).or_default()`: get the list for this key, creating an empty one if it's new.
            self.points
                .entry((label.clone(), id))
                .or_default()
                .push(HistPoint {
                    time: scan.time,
                    min: item.min,
                    qty: item.qty,
                    auctions: item.auctions,
                    mode: mode.clone(),
                });
        }
    }

    /// Record a scan that is in the archive (its points come separately, through [`History::add_point`]),
    /// so the same scan waiting in `Midas.lua` isn't counted twice.
    pub fn add_archived_scan(&mut self, info: ScanInfo) {
        self.seen_scans.insert(info.time);
        self.scans.insert(info.time, info);
    }

    /// Add a point that came from somewhere else (the SQLite archive).
    pub fn add_point(&mut self, label: &str, id: ItemId, point: HistPoint) {
        self.seen_scans.insert(point.time);
        self.points
            .entry((label.to_string(), id))
            .or_default()
            .push(point);
    }

    /// Sort every item's points oldest first. Call once after adding everything.
    pub fn sort(&mut self) {
        for list in self.points.values_mut() {
            list.sort_by_key(|p| p.time);
        }
    }

    pub fn get(&self, label: &str, id: ItemId) -> &[HistPoint] {
        self.points
            .get(&(label.to_string(), id))
            .map_or(&[], |v| v.as_slice())
    }
}

/// Combine the `MidasDB` tables of several accounts into one, the same way the Python portal does:
/// names and listings are merged, for prices the most recently seen record wins, lists are joined.
pub fn merge(dbs: Vec<MidasDb>) -> MidasDb {
    let mut out = MidasDb::default();
    // `for db in dbs` *moves* each table out of the Vec (the Vec is used up), so its contents can be
    // moved into `out` without copying.
    for db in dbs {
        out.names.extend(db.names);
        for (key, items) in db.prices {
            let dst = out.prices.entry(key).or_default();
            for (id, rec) in items {
                let newer = dst.get(&id).is_none_or(|old| rec.seen > old.seen);
                if newer {
                    dst.insert(id, rec);
                }
            }
        }
        for (key, items) in db.listings {
            out.listings.entry(key).or_default().extend(items);
        }
        out.groups.extend(db.groups);
        out.scans.extend(db.scans);
        out.last_scan.extend(db.last_scan);
        out.log.extend(db.log);
        out.post_log.extend(db.post_log);
        out.shop_log.extend(db.shop_log);
        if db.active_ah.is_some() {
            out.active_ah = db.active_ah;
        }
        if db.server_id.is_some() {
            out.server_id = db.server_id;
        }
        // Characters are keyed by GUID, so two accounts never clash; if one ever appears twice, the newer wins.
        for (guid, rec) in db.chars {
            let newer = out
                .chars
                .get(&guid)
                .is_none_or(|old| rec.updated > old.updated);
            if newer {
                out.chars.insert(guid, rec);
            }
        }
        // Ledger entries are per character too; `combine` keeps each entry once if a GUID shows up twice.
        ledger::combine(&mut out.ledger, db.ledger);
        // Recipes and queues are per character (GUID); `extend` adds every pair, replacing any already there.
        out.recipes.extend(db.recipes);
        out.queue.extend(db.queue);
        // Vendor prices are per item: the one seen last wins.
        for (id, v) in db.vendor {
            if out.vendor.get(&id).is_none_or(|old| v.time > old.time) {
                out.vendor.insert(id, v);
            }
        }
    }
    out
}

/// What to sort search results by.
#[derive(Debug, Clone, Copy, PartialEq, Default)]
pub enum SortKey {
    #[default]
    Name,
    Min,
    Mv,
    Qty,
    Seen,
    Trend,
    Id,
}

impl SortKey {
    /// The sort key for a column name as the page sends it (`name`, `m`, `mv`, `q`, `t`, `trend`, `id`).
    /// Anything else sorts by name, as in the Python portal.
    pub fn from_column(name: &str) -> SortKey {
        match name {
            "m" => SortKey::Min,
            "mv" => SortKey::Mv,
            "q" => SortKey::Qty,
            "t" => SortKey::Seen,
            "trend" => SortKey::Trend,
            "id" => SortKey::Id,
            _ => SortKey::Name, // `_` matches everything not listed above
        }
    }

    /// The value a row is sorted by (`None` sorts last; only trend can be missing).
    fn value(self, row: &Row) -> Option<f64> {
        match self {
            SortKey::Name => None,
            SortKey::Min => Some(row.min),
            SortKey::Mv => Some(row.mv),
            SortKey::Qty => Some(row.qty),
            SortKey::Seen => Some(row.seen as f64),
            SortKey::Trend => row.trend,
            SortKey::Id => Some(row.id as f64),
        }
    }
}

/// The answer to one search.
#[derive(Debug, Clone, Serialize)]
pub struct SearchResult {
    /// The AH that was searched.
    pub ah: Option<String>,
    /// How many items matched (before `limit`).
    pub total: usize,
    pub rows: Vec<Row>,
    /// Things the user should know, like ignored category words.
    pub warnings: Vec<String>,
}

/// Whether loading may write new scans into the archive.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum ArchiveMode {
    /// Read the archive only (it's fine if there is none).
    ReadOnly,
    /// Also add the scans waiting in `Midas.lua` to the archive first, like `tools/ingest.py`.
    AddNewScans,
}

/// What happened while loading, for the user.
#[derive(Debug, Default)]
pub struct LoadReport {
    /// Problems that didn't stop loading (a file that couldn't be read, no archive...).
    pub warnings: Vec<String>,
    /// How many scans were added to the archive (always 0 in read-only mode).
    pub archived: usize,
    /// What's in the archive, if there is one.
    pub archive: Option<ArchiveInfo>,
    /// How many SavedVariables files loaded.
    pub files_loaded: usize,
}

/// Load the saved files and the archive and build everything, the way the Python portal does. Never fails
/// as a whole: whatever goes wrong is reported in [`LoadReport::warnings`] and loading carries on.
pub fn load(
    files: &[PathBuf],
    archive_path: &Path,
    mode: ArchiveMode,
    now: i64,
) -> (Data, LoadReport) {
    let mut report = LoadReport::default();
    let mut dbs = Vec::new();
    for path in files {
        match saved::load_file(path) {
            Ok(db) => dbs.push(db),
            Err(e) => report.warnings.push(e.to_string()),
        }
    }
    report.files_loaded = dbs.len();
    if files.is_empty() {
        report
            .warnings
            .push("Midas.lua not found: /reload in game, or set WOW_DIR".into());
    }

    // Open the archive (writing only if asked), add new scans, then read the history out of it.
    let opened = match mode {
        ArchiveMode::AddNewScans => archive::open(archive_path).map(Some),
        ArchiveMode::ReadOnly => archive::open_read_only(archive_path),
    };
    let mut history = History::default();
    let mut archived_ledger = HashMap::new();
    match opened {
        Ok(Some(mut con)) => {
            if mode == ArchiveMode::AddNewScans {
                for db in &dbs {
                    match archive::archive(&mut con, db) {
                        Ok(n) => report.archived += n,
                        Err(e) => report.warnings.push(format!("archiving failed: {e}")),
                    }
                }
            }
            // The ledger goes the same way: archive what is new, then read every entry back (below).
            if mode == ArchiveMode::AddNewScans {
                for db in &dbs {
                    if let Err(e) = ledger::archive(&mut con, db) {
                        report
                            .warnings
                            .push(format!("archiving the ledger failed: {e}"));
                    }
                }
            }
            match ledger::load(&con) {
                Ok(l) => archived_ledger = l,
                Err(e) => report
                    .warnings
                    .push(format!("reading the ledger archive failed: {e}")),
            }
            if let Err(e) = archive::load_history(&con, &mut history) {
                report
                    .warnings
                    .push(format!("reading the archive failed: {e}"));
            }
            report.archive = archive::info(&con).ok();
        }
        Ok(None) => report.warnings.push(format!(
            "no scan archive at {} (history is only the scans waiting in Midas.lua)",
            archive_path.display()
        )),
        Err(e) => report
            .warnings
            .push(format!("could not open {}: {e}", archive_path.display())),
    }

    // Scans in the files that the archive doesn't have yet (all of them in read-only mode, if new).
    for db in &dbs {
        for scan in &db.scans {
            history.add_scan(scan);
        }
    }
    history.sort();
    let mut db = merge(dbs);
    // Entries the addon has since dropped (past its cap) come back from the archive.
    ledger::combine(&mut db.ledger, archived_ledger);
    (Data::new(db, history, now), report)
}

/// The loaded data, ready to search.
pub struct Data {
    pub db: MidasDb,
    pub history: History,
    /// Searchable rows per AH key, sorted by item ID.
    rows: HashMap<String, Vec<Row>>,
}

impl Data {
    /// Build everything from merged saved data and history. `now` is the current Unix time.
    pub fn new(db: MidasDb, history: History, now: i64) -> Data {
        let mut data = Data {
            db,
            history,
            rows: HashMap::new(),
        };
        data.build_rows(now);
        data
    }

    /// Data from SavedVariables alone: history is only the scans still waiting in the files.
    pub fn from_saved(dbs: Vec<MidasDb>, now: i64) -> Data {
        let db = merge(dbs);
        let mut history = History::default();
        for scan in &db.scans {
            history.add_scan(scan);
        }
        history.sort();
        Data::new(db, history, now)
    }

    fn build_rows(&mut self, now: i64) {
        let mut all = HashMap::new();
        for (key, items) in &self.db.prices {
            let mut rows: Vec<Row> = items
                .iter()
                .map(|(&id, rec)| {
                    let points = self.item_points(key, id);
                    // A lowest price of 0 means "unknown" (the file never has a real 0), so no trend.
                    let current = (rec.min > 0.0).then_some(rec.min);
                    Row {
                        id,
                        name: self.db.names.get(&id).cloned(),
                        min: rec.min,
                        mv: market_value(&rec.history).unwrap_or(0.0),
                        qty: rec.qty,
                        seen: rec.seen,
                        trend: trend(&points, current, now, TREND_DAYS),
                    }
                })
                .collect();
            rows.sort_by_key(|r| r.id);
            all.insert(key.clone(), rows);
        }
        self.rows = all;
    }

    /// Price points for one item on one AH, oldest first: scan history plus the price database's own
    /// timestamped samples (`item_points` in Python).
    pub fn item_points(&self, key: &str, id: ItemId) -> Vec<PricePoint> {
        // A BTreeMap keeps its keys sorted, so the points come out in time order, and a time that's
        // already there is not overwritten (`or_insert` only inserts when the key is new).
        let mut by_time: BTreeMap<i64, f64> = BTreeMap::new();
        for p in self.history.get(ah_label(key), id) {
            if p.min > 0.0 {
                by_time.entry(p.time).or_insert(p.min);
            }
        }
        if let Some(rec) = self.db.prices.get(key).and_then(|items| items.get(&id)) {
            // Older files have no per-sample times; then only the newest sample gets a time (`st`).
            let times: Vec<Option<i64>> = if rec.history_times.is_empty() {
                let mut t = vec![None; rec.history.len().saturating_sub(1)];
                t.push(rec.sample_time);
                t
            } else {
                rec.history_times.iter().map(|&t| Some(t)).collect()
            };
            // `zip` walks two lists side by side and stops at the shorter one, like Python's zip.
            for (&price, time) in rec.history.iter().zip(times) {
                if let Some(t) = time {
                    if price > 0.0 && t != 0 {
                        by_time.entry(t).or_insert(price);
                    }
                }
            }
            if rec.min > 0.0 && rec.seen != 0 {
                by_time.entry(rec.seen).or_insert(rec.min);
            }
        }
        by_time
            .into_iter()
            .map(|(time, price)| PricePoint { time, price })
            .collect()
    }

    /// AH keys, the active one first, then by label.
    pub fn ah_keys(&self) -> Vec<&str> {
        let active = self.db.active_ah.as_deref();
        let mut keys: Vec<&str> = self.db.prices.keys().map(String::as_str).collect();
        // Sorting by a tuple compares the first part, then the second...: `false` sorts before `true`.
        keys.sort_by_key(|&k| (Some(k) != active, ah_label(k).to_string(), k.to_string()));
        keys
    }

    /// The AH to show: `ah` if it has prices, otherwise the first of [`Data::ah_keys`]. `None` with no prices at all.
    pub fn resolve_ah<'a>(&'a self, ah: Option<&'a str>) -> Option<&'a str> {
        match ah {
            Some(k) if self.rows.contains_key(k) => Some(k),
            _ => self.ah_keys().first().copied(),
        }
    }

    /// The rows of one AH (empty if unknown).
    pub fn rows(&self, key: &str) -> &[Row] {
        self.rows.get(key).map_or(&[], |v| v.as_slice())
    }

    fn find_group(&self, name: &str) -> Option<&Group> {
        self.db
            .groups
            .iter()
            .find(|g| g.name.to_lowercase() == name.to_lowercase())
    }

    /// The item IDs in a group on one AH: its items plus whatever its saved searches match right now.
    pub fn group_items(
        &self,
        group: &Group,
        key: &str,
        now: i64,
        warnings: &mut Vec<String>,
    ) -> HashSet<ItemId> {
        let mut ids = HashSet::new();
        for entry in &group.entries {
            match entry {
                GroupEntry::Item { id } => {
                    ids.insert(*id);
                }
                GroupEntry::Query { text } => {
                    let q = query::parse(text);
                    if !q.unsupported.is_empty() {
                        warnings.push(format!(
                            "group {}: saved search \"{text}\" uses categories, which only the game \
                             knows; its items are left out here",
                            group.name
                        ));
                        continue;
                    }
                    ids.extend(
                        self.rows(key)
                            .iter()
                            .filter(|r| q.matches(r, now, None))
                            .map(|r| r.id),
                    );
                }
                GroupEntry::Unknown => {}
            }
        }
        ids
    }

    /// Search one AH (the active one if `ah` is missing or unknown). Same rules as the portal's search box.
    pub fn search(
        &self,
        text: &str,
        ah: Option<&str>,
        sort: SortKey,
        desc: bool,
        limit: usize,
        now: i64,
    ) -> SearchResult {
        let Some(key) = self.resolve_ah(ah) else {
            return SearchResult {
                ah: None,
                total: 0,
                rows: Vec::new(),
                warnings: vec!["no price data yet: scan in game, then /reload".into()],
            };
        };

        let q = query::parse(text);
        let mut warnings = Vec::new();
        if !q.unsupported.is_empty() {
            warnings.push(format!(
                "category filters ({}) need the game client and are ignored here",
                q.unsupported.join(" ")
            ));
        }
        let group_ids = q.group.as_deref().map(|name| match self.find_group(name) {
            Some(g) => self.group_items(g, key, now, &mut warnings),
            None => {
                warnings.push(format!("no group named \"{name}\""));
                HashSet::new()
            }
        });

        let mut rows: Vec<Row> = self
            .rows(key)
            .iter()
            .filter(|r| q.matches(r, now, group_ids.as_ref()))
            .cloned()
            .collect();
        sort_rows(&mut rows, sort, desc);

        let total = rows.len();
        rows.truncate(limit);
        SearchResult {
            ah: Some(key.to_string()),
            total,
            rows,
            warnings,
        }
    }
}

/// Sort like the Python portal: by name (items without a name last), or by a number with missing values
/// (no trend) always at the end. Ties keep item-ID order.
fn sort_rows(rows: &mut [Row], sort: SortKey, desc: bool) {
    if sort == SortKey::Name {
        // `~` sorts after letters, so nameless items go last (first when descending), as in Python.
        let key = |r: &Row| r.name.as_deref().unwrap_or("~").to_lowercase();
        rows.sort_by(|a, b| {
            let order = key(a).cmp(&key(b)).then(a.id.cmp(&b.id));
            if desc {
                order.reverse()
            } else {
                order
            }
        });
        return;
    }
    rows.sort_by(|a, b| match (sort.value(a), sort.value(b)) {
        (Some(x), Some(y)) => {
            let order = x.total_cmp(&y);
            if desc {
                order.reverse()
            } else {
                order
            }
        }
        // Missing values go last whichever way we sort.
        (Some(_), None) => std::cmp::Ordering::Less,
        (None, Some(_)) => std::cmp::Ordering::Greater,
        (None, None) => std::cmp::Ordering::Equal,
    });
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::saved::{PriceRec, ScanItem};

    const NOW: i64 = 1_000_000;
    const AH: &str = "6933|1|Alliance";

    fn rec(min: f64, history: Vec<f64>, times: Vec<i64>, seen: i64) -> PriceRec {
        PriceRec {
            min,
            qty: 10.0,
            seen,
            history,
            history_times: times,
            sample_time: None,
        }
    }

    /// A small data set: two herbs and a flask, a group with an item and a saved search.
    fn sample() -> Data {
        // *Struct update syntax*: set the fields you care about, `..Default::default()` fills the rest.
        let mut db = MidasDb {
            active_ah: Some(AH.into()),
            ..Default::default()
        };
        db.names.insert(2447, "Peacebloom".into());
        db.names.insert(785, "Mageroyal".into());
        db.names.insert(13510, "Flask of the Titans".into());
        let items = db.prices.entry(AH.into()).or_default();
        items.insert(2447, rec(4000.0, vec![5000.0], vec![NOW - 86400], NOW - 60));
        items.insert(785, rec(2000.0, vec![2000.0], vec![NOW - 3600], NOW - 60));
        items.insert(
            13510,
            rec(1100000.0, vec![1200000.0], vec![NOW - 86400], NOW - 60),
        );
        db.groups.push(Group {
            name: "Herbs".into(),
            created: None,
            entries: vec![
                GroupEntry::Item { id: 2447 },
                GroupEntry::Query {
                    text: "mageroyal".into(),
                },
            ],
        });
        Data::from_saved(vec![db], NOW)
    }

    fn ids(r: &SearchResult) -> Vec<ItemId> {
        r.rows.iter().map(|r| r.id).collect()
    }

    #[test]
    fn rows_have_market_value_and_trend() {
        let d = sample();
        let peace = d.rows(AH).iter().find(|r| r.id == 2447).unwrap();
        assert_eq!(peace.mv, 5000.0);
        // 5000 a day ago, 4000 now: -20%.
        assert_eq!(peace.trend.map(f64::round), Some(-20.0));
        // Mageroyal's only sample is 1h old: too close for a trend.
        let mage = d.rows(AH).iter().find(|r| r.id == 785).unwrap();
        assert_eq!(mage.trend, None);
    }

    #[test]
    fn search_sorts_by_name_by_default() {
        let r = sample().search("", None, SortKey::Name, false, 100, NOW);
        assert_eq!(ids(&r), vec![13510, 785, 2447]); // Flask, Mageroyal, Peacebloom
        assert_eq!(r.ah.as_deref(), Some(AH));
        assert_eq!(r.total, 3);
    }

    #[test]
    fn search_sort_by_number_and_limit() {
        let r = sample().search("", None, SortKey::Min, true, 2, NOW);
        assert_eq!(ids(&r), vec![13510, 2447]);
        assert_eq!(
            r.total, 3,
            "total counts every match, not just the shown ones"
        );
    }

    #[test]
    fn missing_trend_sorts_last_both_ways() {
        let up = sample().search("", None, SortKey::Trend, false, 100, NOW);
        let down = sample().search("", None, SortKey::Trend, true, 100, NOW);
        assert_eq!(*ids(&up).last().unwrap(), 785);
        assert_eq!(*ids(&down).last().unwrap(), 785);
    }

    #[test]
    fn group_search_includes_saved_search_items() {
        let r = sample().search("g:herbs", None, SortKey::Name, false, 100, NOW);
        assert_eq!(ids(&r), vec![785, 2447]);
        assert!(r.warnings.is_empty());
    }

    #[test]
    fn unknown_group_and_categories_warn() {
        let r = sample().search("g:nope t:herb", None, SortKey::Name, false, 100, NOW);
        assert_eq!(r.total, 0);
        assert_eq!(r.warnings.len(), 2);
    }

    #[test]
    fn scans_add_history_points_once() {
        let mut scan = Scan {
            time: NOW - 2 * 86400,
            realm: Some(AH.into()),
            mode: Some("quick".into()),
            ..Scan::default()
        };
        scan.items.insert(
            785,
            ScanItem {
                min: 1000.0,
                qty: Some(5.0),
                auctions: None,
            },
        );
        let mut h = History::default();
        h.add_scan(&scan);
        h.add_scan(&scan); // the same scan again is ignored
        assert_eq!(h.get("Alliance", 785).len(), 1);
        assert!(h.has_scan(NOW - 2 * 86400));
    }

    #[test]
    fn merge_keeps_the_newest_price() {
        let mut a = MidasDb::default();
        a.prices
            .entry(AH.into())
            .or_default()
            .insert(1, rec(100.0, vec![], vec![], 10));
        let mut b = MidasDb::default();
        b.prices
            .entry(AH.into())
            .or_default()
            .insert(1, rec(200.0, vec![], vec![], 20));
        assert_eq!(merge(vec![a, b]).prices[AH][&1].min, 200.0);
    }

    /// A real file and a real archive, in a folder of their own under the system's temp folder.
    #[test]
    fn load_keeps_ledger_entries_the_file_has_dropped() {
        let dir = std::env::temp_dir().join(format!("midas-ledger-test-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let file = dir.join("Midas.lua");
        let archive_path = dir.join("midas.sqlite");
        let entry = |t: i64| {
            format!("{{ [\"k\"] = \"buy\", [\"id\"] = 10, [\"q\"] = 1, [\"tot\"] = 5, [\"t\"] = {t} }},")
        };
        let write = |entries: &[i64]| {
            let list: String = entries.iter().map(|&t| entry(t)).collect();
            std::fs::write(
                &file,
                format!("MidasDB = {{ [\"ledger\"] = {{ [\"G1\"] = {{ {list} }} }} }}"),
            )
            .unwrap();
        };

        write(&[100, 200]);
        let (data, report) = load(
            std::slice::from_ref(&file),
            &archive_path,
            ArchiveMode::AddNewScans,
            1000,
        );
        assert!(report.warnings.is_empty(), "{:?}", report.warnings);
        assert_eq!(data.db.ledger["G1"].len(), 2);

        // The addon's cap dropped the first entry and a new one came in.
        write(&[200, 300]);
        let (data, _) = load(
            std::slice::from_ref(&file),
            &archive_path,
            ArchiveMode::AddNewScans,
            1000,
        );
        let times: Vec<i64> = data.db.ledger["G1"].iter().map(|e| e.t).collect();
        // Clean up before asserting, so a failure doesn't leave the folder behind.
        std::fs::remove_dir_all(&dir).ok();
        assert_eq!(
            times,
            vec![100, 200, 300],
            "the archived entry comes back, each entry once"
        );
    }
}
