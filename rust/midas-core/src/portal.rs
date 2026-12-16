//! What the portal page asks for, as JSON-ready structs: the rest of the `Data` class in `tools/portal.py`
//! (`state`, `item`, `groups`, `scan_list`, `logs`, and re-reading `Midas.lua` when the game writes it).
//!
//! Every struct here derives `Serialize`, so the desktop app can hand it straight to the page. The JSON
//! keys must match what `tools/portal.html` reads, which is why some fields are renamed.
//!
//! - [`Portal`] owns the loaded data and reloads it when a SavedVariables file changes.
//! - [`Snapshot`] is one load of the data, and answers the page's questions.

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::LazyLock;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use regex::{Captures, Regex};
use serde::Serialize;

use crate::chars::{self, CharsView, WhereRow};
use crate::crafting::{self, CraftChar, QueueView, RecipeRow};
use crate::data::{self, ArchiveMode, Data, LoadReport, ScanInfo, SearchResult, SortKey};
use crate::ledger::{self, LedgerView};
use crate::prices::{ah_label, market_value, trend, PricePoint, TREND_DAYS};
use crate::query::Row;
use crate::saved::{self, Group, GroupEntry, ItemId, LastScan};
use crate::timing;

/// The most rows one search may return, as in the Python portal.
pub const MAX_LIMIT: usize = 5000;

// ------------------------------------------------------------------------------------------------
// Reloading
// ------------------------------------------------------------------------------------------------

/// Each SavedVariables file with the time it was last written. Two equal stamps mean nothing changed.
type Stamp = Vec<(PathBuf, SystemTime)>;

/// The files that exist right now, with their modification times (files that vanished are left out).
fn stamp(files: &[PathBuf]) -> Stamp {
    files
        .iter()
        // `?` works inside a closure that returns `Option`: any `None` skips the file.
        .filter_map(|p| Some((p.clone(), std::fs::metadata(p).ok()?.modified().ok()?)))
        .collect()
}

/// Seconds since 1970 as a float, like Python's `time.time()`.
fn seconds(t: SystemTime) -> f64 {
    t.duration_since(UNIX_EPOCH)
        .map_or(0.0, |d| d.as_secs_f64())
}

/// The current time, like Python's `time.time()`.
pub fn now() -> f64 {
    seconds(SystemTime::now())
}

/// The portal's data source: where to look for files, and the latest load.
pub struct Portal {
    wow: PathBuf,
    archive_path: PathBuf,
    mode: ArchiveMode,
    /// `None` until the first load, and after [`Portal::reload`] throws the old one away.
    snapshot: Option<Snapshot>,
}

impl Portal {
    /// Nothing is read yet: the first [`Portal::current`] call loads.
    pub fn new(wow: PathBuf, archive_path: PathBuf, mode: ArchiveMode) -> Portal {
        Portal {
            wow,
            archive_path,
            mode,
            snapshot: None,
        }
    }

    /// The current data, re-read first if the game wrote `Midas.lua` since the last load (the Python
    /// portal's `maybe_reload`). Cheap when nothing changed: it only checks the files' times.
    pub fn current(&mut self) -> &Snapshot {
        let stamp = stamp(&saved::saved_files(&self.wow));
        if self.snapshot.as_ref().is_some_and(|s| s.stamp != stamp) {
            self.snapshot = None;
        }
        // `get_or_insert_with` returns what's in the Option, filling it first by running the closure if
        // it's `None`. The closure borrows two *other* fields of `self` while `self.snapshot` is borrowed
        // mutably. Rust allows that because the borrows don't overlap. Borrowing all of `self` would not
        // compile.
        let (archive_path, mode) = (&self.archive_path, self.mode);
        self.snapshot
            .get_or_insert_with(|| Snapshot::load(stamp, archive_path, mode))
    }

    /// Has the game written `Midas.lua` since the data was loaded? `false` before the first load: there is
    /// nothing on screen to refresh yet. (The desktop app's watcher thread asks this every few seconds.)
    /// The game folder and the archive this portal reads (the app's Sync box syncs the same files).
    pub fn paths(&self) -> (&Path, &Path) {
        (&self.wow, &self.archive_path)
    }

    pub fn files_changed(&self) -> bool {
        let Some(snapshot) = &self.snapshot else {
            return false;
        };
        snapshot.stamp != stamp(&saved::saved_files(&self.wow))
    }

    /// Read everything again now, even if nothing changed (the Reload button).
    pub fn reload(&mut self) -> &Snapshot {
        self.snapshot = None;
        self.current()
    }
}

// ------------------------------------------------------------------------------------------------
// One load
// ------------------------------------------------------------------------------------------------

/// Everything from one load, plus when and how it happened.
pub struct Snapshot {
    pub data: Data,
    pub report: LoadReport,
    stamp: Stamp,
    mode: ArchiveMode,
    /// When the load finished (Unix seconds).
    pub loaded_at: f64,
    pub load_seconds: f64,
}

impl Snapshot {
    /// Load the files in `stamp` and the archive.
    pub fn load(stamp: Stamp, archive_path: &Path, mode: ArchiveMode) -> Snapshot {
        let started = Instant::now();
        let files: Vec<PathBuf> = stamp.iter().map(|(p, _)| p.clone()).collect();
        let (data, report) = data::load(&files, archive_path, mode, now() as i64);
        Snapshot {
            data,
            report,
            stamp,
            mode,
            loaded_at: now(),
            load_seconds: started.elapsed().as_secs_f64(),
        }
    }

    /// A snapshot of data built some other way (tests, or the CLI), with no files behind it.
    pub fn from_data(data: Data) -> Snapshot {
        Snapshot {
            data,
            report: LoadReport::default(),
            stamp: Vec::new(),
            mode: ArchiveMode::ReadOnly,
            loaded_at: now(),
            load_seconds: 0.0,
        }
    }

    /// The header and status line: AHs, load time, counts, warnings (`/api/state`).
    pub fn state(&self, now: f64) -> StateView {
        let db = &self.data.db;
        let scans = &self.data.history.scans;
        StateView {
            ahs: self
                .data
                .ah_keys()
                .into_iter()
                .map(|key| AhInfo {
                    key: key.to_string(),
                    label: ah_label(key).to_string(),
                    items: self.data.rows(key).len(),
                    last_scan: db.last_scan.get(key).cloned(),
                })
                .collect(),
            active_ah: db.active_ah.clone(),
            loaded_at: self.loaded_at,
            load_seconds: (self.load_seconds * 100.0).round() / 100.0,
            files: self
                .stamp
                .iter()
                .map(|(path, mtime)| FileInfo {
                    path: path.display().to_string(),
                    mtime: seconds(*mtime),
                })
                .collect(),
            names: db.names.len(),
            scans: scans.len(),
            archived: scans.values().filter(|s| s.archived).count(),
            // A BTreeMap is sorted, so its last key is the newest scan.
            last_scan_time: scans.keys().next_back().copied(),
            added_on_load: self.report.archived,
            ingest: self.mode == ArchiveMode::AddNewScans,
            groups: db.groups.iter().map(|g| g.name.clone()).collect(),
            warnings: self.report.warnings.clone(),
            now,
        }
    }

    /// Search one AH (`/api/search`). `sort` is a column name from the page; `limit` is capped at [`MAX_LIMIT`].
    pub fn search(
        &self,
        text: &str,
        ah: Option<&str>,
        sort: &str,
        desc: bool,
        limit: usize,
        now: f64,
    ) -> SearchResult {
        let sort = SortKey::from_column(sort);
        self.data
            .search(text, ah, sort, desc, limit.min(MAX_LIMIT), now as i64)
    }

    /// Everything about one item on every AH: prices, chart points, scans, listings, groups (`/api/item`).
    pub fn item(&self, id: ItemId, now: f64) -> ItemView {
        let now = now as i64;
        let data = &self.data;
        let mut out = ItemView {
            id,
            name: data.db.names.get(&id).cloned(),
            ahs: Vec::new(),
            listings: Vec::new(),
            groups: Vec::new(),
        };
        let keys = data.ah_keys();
        for &key in &keys {
            let label = ah_label(key);
            let rec = data.db.prices.get(key).and_then(|items| items.get(&id));
            let hist = data.history.get(label, id);
            if rec.is_none() && hist.is_empty() {
                continue;
            }
            let points = data.item_points(key, id);
            // `Option::and_then` / `filter` chain: "if there is a record, and its price is known".
            let min = rec.map(|r| r.min).filter(|&m| m > 0.0);
            out.ahs.push(ItemAh {
                key: key.to_string(),
                label: label.to_string(),
                min,
                mv: rec.and_then(|r| market_value(&r.history)),
                qty: rec.map(|r| r.qty),
                seen: rec.map(|r| r.seen).filter(|&t| t != 0),
                trend: trend(&points, min, now, TREND_DAYS),
                points: points.iter().map(Point::from).collect(),
                scans: hist
                    .iter()
                    .map(|p| ScanPoint {
                        time: p.time,
                        price: (p.min > 0.0).then_some(p.min),
                        qty: p.qty,
                        auctions: p.auctions,
                        mode: p.mode.clone(),
                    })
                    .collect(),
            });
            // Seller names are left out on purpose, as in the tooltip (`saved` never even reads them).
            if let Some(l) = data.db.listings.get(key).and_then(|items| items.get(&id)) {
                out.listings.push(ListingView {
                    key: key.to_string(),
                    label: label.to_string(),
                    time: (l.time != 0).then_some(l.time),
                    kind: l.kind.clone(),
                    rows: l
                        .rows
                        .iter()
                        .map(|r| ListingRowView {
                            price: r.price,
                            qty: r.qty,
                        })
                        .collect(),
                });
            }
        }
        // Group membership is judged on the first AH only, as in Python (saved searches depend on the AH).
        let first = keys.first().copied().unwrap_or("");
        for g in &data.db.groups {
            if data
                .group_items(g, first, now, &mut Vec::new())
                .contains(&id)
            {
                out.groups.push(g.name.clone());
            }
        }
        out
    }

    /// Every group with its items on one AH (`/api/groups`).
    pub fn groups(&self, ah: Option<&str>, now: f64) -> GroupsView {
        let now = now as i64;
        let data = &self.data;
        let key = data.resolve_ah(ah);
        let rows = data.rows(key.unwrap_or(""));
        let groups = data
            .db
            .groups
            .iter()
            .map(|g| self.group_view(g, key.unwrap_or(""), rows, now))
            .collect();
        GroupsView {
            ah: key.map(str::to_string),
            groups,
        }
    }

    fn group_view(&self, g: &Group, key: &str, rows: &[Row], now: i64) -> GroupView {
        let mut warnings = Vec::new();
        let ids: HashSet<ItemId> = self.data.group_items(g, key, now, &mut warnings);
        let mut items: Vec<GroupRow> = ids
            .into_iter()
            .map(|id| match rows.iter().find(|r| r.id == id) {
                Some(r) => GroupRow::from(r),
                // An item with no price on this AH: just its ID and name.
                None => GroupRow {
                    id,
                    name: self.data.db.names.get(&id).cloned(),
                    ..GroupRow::default()
                },
            })
            .collect();
        // Python sorts a set, whose order is random, so ties are broken by ID here to keep it stable.
        items.sort_by_key(|r| (r.name.as_deref().unwrap_or("~").to_lowercase(), r.id));
        GroupView {
            name: g.name.clone(),
            created: g.created,
            warnings,
            queries: g
                .entries
                .iter()
                .filter_map(|e| match e {
                    GroupEntry::Query { text } => Some(text.clone()),
                    _ => None,
                })
                .collect(),
            items,
        }
    }

    /// Every character's card and the totals (`/api/chars`, desktop app only).
    pub fn chars(&self) -> CharsView {
        chars::overview(&self.data)
    }

    /// "Where is it?" across characters, most valuable first (`/api/holdings`, desktop app only).
    pub fn holdings(&self, q: &str, limit: usize) -> Vec<WhereRow> {
        chars::where_is(&self.data, q, limit.clamp(1, MAX_LIMIT))
    }

    /// Characters with recorded recipes, their professions and queue sizes (desktop app only).
    pub fn crafting(&self) -> Vec<CraftChar> {
        crafting::overview(&self.data)
    }

    /// One character's recipes, priced and sorted (`by`: now, profit, margin, cost, sale or name).
    pub fn recipes(
        &self,
        guid: &str,
        prof: Option<&str>,
        all: bool,
        by: &str,
        desc: bool,
        now: i64,
    ) -> Vec<RecipeRow> {
        crafting::recipe_rows(&self.data, guid, prof, !all, by, desc, now)
    }

    /// One character's crafting queue, priced.
    pub fn craft_queue(&self, guid: &str, now: i64) -> QueueView {
        crafting::queue_view(&self.data, guid, now)
    }

    /// Best day to buy and sell (#24) on one AH: the market's week, and the items whose price swings most by
    /// weekday. `utc_offset` is the page's time zone in seconds east of UTC (weekdays are the player's own).
    pub fn timing(&self, ah: Option<&str>, utc_offset: i64, limit: usize) -> TimingView {
        let data = &self.data;
        let Some(key) = data.resolve_ah(ah) else {
            return TimingView::default();
        };
        let mut items: Vec<(TimingRow, timing::Week)> = Vec::new();
        let mut span_days: f64 = 0.0;
        for row in data.rows(key) {
            let points = data.item_points(key, row.id);
            if points.len() < timing::MIN_POINTS {
                continue;
            }
            let week = timing::week(&points, utc_offset);
            span_days = span_days.max(week.span_days);
            let r = TimingRow {
                id: row.id,
                name: row.name.clone(),
                mv: row.mv,
                qty: row.qty,
                points: week.points,
                cheapest: week.cheapest,
                dearest: week.dearest,
                swing: week.swing,
            };
            items.push((r, week));
        }
        let weeks: Vec<&timing::Week> = items.iter().map(|(_, w)| w).collect();
        let market = timing::market(&weeks);
        let mut after = Vec::new();
        let mut rest = Vec::new();
        for w in weeks.iter().filter(|w| w.enough) {
            after.extend(w.after_reset);
            rest.extend(w.rest_of_week);
        }
        let considered = items.len();
        // Counted before `items` is consumed below: `weeks` borrows from `items`, so it must be done first.
        let enough = weeks.iter().filter(|w| w.enough).count();
        // Ranked by swing, among items many players trade (100+ listed, 10s or more): a weekly rhythm comes
        // from lots of buyers and sellers, and a thin market's one odd listing would look like one.
        let mut rows: Vec<TimingRow> = items
            .into_iter()
            .map(|(r, _)| r)
            .filter(|r| r.swing.is_some() && r.mv >= 1000.0 && r.qty >= 100.0)
            .collect();
        rows.sort_by(|a, b| b.swing.unwrap_or(0.0).total_cmp(&a.swing.unwrap_or(0.0)));
        let patterns = rows.len();
        rows.truncate(limit);
        TimingView {
            key: key.to_string(),
            label: ah_label(key).to_string(),
            span_days,
            considered,
            enough,
            market,
            after_reset: timing::median(&mut after),
            rest_of_week: timing::median(&mut rest),
            patterns,
            rows,
        }
    }

    /// One item's week on every AH that has history for it (the item page's "Best day" section). Archived
    /// scans are kept by AH label ("Alliance"), so two keys with the same label share them: one week per label
    /// (the active AH's, as `ah_keys` lists it first), not the same week twice.
    pub fn item_week(&self, id: ItemId, utc_offset: i64) -> Vec<ItemWeek> {
        let data = &self.data;
        let mut labels = HashSet::new();
        data.ah_keys()
            .into_iter()
            // `insert` returns false when the label was already there.
            .filter(|key| labels.insert(ah_label(key)))
            .filter_map(|key| {
                let points = data.item_points(key, id);
                (!points.is_empty()).then(|| ItemWeek {
                    key: key.to_string(),
                    label: ah_label(key).to_string(),
                    week: timing::week(&points, utc_offset),
                })
            })
            .collect()
    }

    /// The ledger: every entry newest first, money in and out per item, and the totals (desktop app only).
    pub fn ledger(&self) -> LedgerView {
        let char_names = self
            .data
            .db
            .chars
            .iter()
            .map(|(guid, c)| (guid.clone(), c.name.clone()))
            .collect();
        ledger::view(&self.data.db.ledger, &self.data.db.names, &char_names)
    }

    /// Every scan, newest first (`/api/scans`).
    pub fn scans(&self) -> Vec<ScanInfo> {
        // `.rev()` walks the sorted map backwards: newest first.
        self.data.history.scans.values().rev().cloned().collect()
    }

    /// The three logs without the game's colour and texture codes (`/api/logs`).
    pub fn logs(&self) -> Logs {
        let clean = |lines: &[String]| -> Vec<String> {
            lines
                .iter()
                .filter(|l| !l.is_empty())
                .map(|l| plain(l))
                .collect()
        };
        let db = &self.data.db;
        Logs {
            log: clean(&db.log),
            post_log: clean(&db.post_log),
            shop_log: clean(&db.shop_log),
        }
    }
}

// ------------------------------------------------------------------------------------------------
// What the page receives
//
// `#[serde(rename_all = "camelCase")]` renames every field at once: `loaded_at` -> `loadedAt`. A single
// `#[serde(rename = "...")]` overrides that for one field. Field order is the JSON key order.
// ------------------------------------------------------------------------------------------------

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StateView {
    pub ahs: Vec<AhInfo>,
    #[serde(rename = "activeAH")]
    pub active_ah: Option<String>,
    pub loaded_at: f64,
    pub load_seconds: f64,
    pub files: Vec<FileInfo>,
    /// How many item names are known.
    pub names: usize,
    pub scans: usize,
    pub archived: usize,
    pub last_scan_time: Option<i64>,
    pub added_on_load: usize,
    /// Whether new scans are archived on load.
    pub ingest: bool,
    pub groups: Vec<String>,
    pub warnings: Vec<String>,
    pub now: f64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AhInfo {
    pub key: String,
    pub label: String,
    pub items: usize,
    pub last_scan: Option<LastScan>,
}

#[derive(Debug, Serialize)]
pub struct FileInfo {
    pub path: String,
    pub mtime: f64,
}

#[derive(Debug, Serialize)]
pub struct ItemView {
    pub id: ItemId,
    pub name: Option<String>,
    pub ahs: Vec<ItemAh>,
    pub listings: Vec<ListingView>,
    pub groups: Vec<String>,
}

/// The Timing page (`timing`): see [`Snapshot::timing`].
#[derive(Debug, Clone, Default, Serialize)]
pub struct TimingView {
    pub key: String,
    pub label: String,
    /// The longest history of any item, in days.
    pub span_days: f64,
    /// Items with enough points to look at, and those with enough history to name days.
    pub considered: usize,
    pub enough: usize,
    pub market: Vec<timing::Day>,
    pub after_reset: Option<f64>,
    pub rest_of_week: Option<f64>,
    /// Items in the ranking before `limit` cut it short.
    pub patterns: usize,
    pub rows: Vec<TimingRow>,
}

#[derive(Debug, Clone, Serialize)]
pub struct TimingRow {
    pub id: ItemId,
    pub name: Option<String>,
    pub mv: f64,
    #[serde(rename = "q")]
    pub qty: f64,
    pub points: usize,
    pub cheapest: Option<u8>,
    pub dearest: Option<u8>,
    pub swing: Option<f64>,
}

#[derive(Debug, Clone, Serialize)]
pub struct ItemWeek {
    pub key: String,
    pub label: String,
    #[serde(flatten)]
    pub week: timing::Week,
}

/// One item on one AH. Every number is `Option`: `null` in JSON when unknown (the page shows "–").
#[derive(Debug, Serialize)]
pub struct ItemAh {
    pub key: String,
    pub label: String,
    #[serde(rename = "m")]
    pub min: Option<f64>,
    pub mv: Option<f64>,
    #[serde(rename = "q")]
    pub qty: Option<f64>,
    #[serde(rename = "t")]
    pub seen: Option<i64>,
    pub trend: Option<f64>,
    pub points: Vec<Point>,
    pub scans: Vec<ScanPoint>,
}

/// One chart point: `{"t": time, "p": price}`.
#[derive(Debug, Serialize, PartialEq)]
pub struct Point {
    #[serde(rename = "t")]
    pub time: i64,
    #[serde(rename = "p")]
    pub price: f64,
}

// `From<&PricePoint>` lets `.map(Point::from)` convert each chart point.
impl From<&PricePoint> for Point {
    fn from(p: &PricePoint) -> Self {
        Point {
            time: p.time,
            price: p.price,
        }
    }
}

/// One item in one archived or waiting scan.
#[derive(Debug, Serialize)]
pub struct ScanPoint {
    #[serde(rename = "t")]
    pub time: i64,
    #[serde(rename = "p")]
    pub price: Option<f64>,
    #[serde(rename = "q")]
    pub qty: Option<f64>,
    #[serde(rename = "n")]
    pub auctions: Option<f64>,
    pub mode: String,
}

#[derive(Debug, Serialize)]
pub struct ListingView {
    pub key: String,
    pub label: String,
    #[serde(rename = "t")]
    pub time: Option<i64>,
    pub kind: Option<String>,
    pub rows: Vec<ListingRowView>,
}

#[derive(Debug, Serialize)]
pub struct ListingRowView {
    #[serde(rename = "p")]
    pub price: f64,
    #[serde(rename = "q")]
    pub qty: f64,
}

#[derive(Debug, Serialize)]
pub struct GroupsView {
    pub ah: Option<String>,
    pub groups: Vec<GroupView>,
}

#[derive(Debug, Serialize)]
pub struct GroupView {
    pub name: String,
    pub created: Option<i64>,
    pub warnings: Vec<String>,
    /// The group's saved searches.
    pub queries: Vec<String>,
    pub items: Vec<GroupRow>,
}

/// A row in a group table. Like [`Row`], but every number can be missing, for items with no price yet.
#[derive(Debug, Default, Serialize, PartialEq)]
pub struct GroupRow {
    pub id: ItemId,
    pub name: Option<String>,
    #[serde(rename = "m")]
    pub min: Option<f64>,
    pub mv: Option<f64>,
    #[serde(rename = "q")]
    pub qty: Option<f64>,
    #[serde(rename = "t")]
    pub seen: Option<i64>,
    pub trend: Option<f64>,
}

impl From<&Row> for GroupRow {
    fn from(r: &Row) -> Self {
        GroupRow {
            id: r.id,
            name: r.name.clone(),
            min: Some(r.min),
            mv: Some(r.mv),
            qty: Some(r.qty),
            seen: Some(r.seen),
            trend: r.trend,
        }
    }
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Logs {
    pub log: Vec<String>,
    pub post_log: Vec<String>,
    pub shop_log: Vec<String>,
}

// ------------------------------------------------------------------------------------------------
// Log text
// ------------------------------------------------------------------------------------------------

// A `static` is one value for the whole program. `LazyLock` builds it the first time it's used (and
// only once, even if two threads arrive together), so each pattern is compiled once, not per line.
// The patterns are the same as `plain` in tools/portal.py.
static TEXTURE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\|T([^|]*)\|t").unwrap());
static COLOUR: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"\|c[0-9a-fA-F]{8}|\|r").unwrap());
static COIN_SPACE: LazyLock<Regex> = LazyLock::new(|| Regex::new(r"(\d) ([gsc])\b").unwrap());

/// Strip WoW UI escape codes from a log line: coin textures become g/s/c, colours and other textures vanish.
/// `"31|T...UI-SilverIcon...|t 49|T...UI-CopperIcon...|t"` -> `"31s 49c"`.
pub fn plain(text: &str) -> String {
    // `replace_all` with a closure: for each match, the closure decides the replacement text.
    let text = TEXTURE.replace_all(text, |caps: &Captures| {
        let path = &caps[1];
        if path.contains("UI-GoldIcon") {
            "g"
        } else if path.contains("UI-SilverIcon") {
            "s"
        } else if path.contains("UI-CopperIcon") {
            "c"
        } else {
            ""
        }
    });
    let text = COLOUR.replace_all(&text, "");
    // `${1}${2}`: the two captured groups, i.e. drop the space between a number and its coin letter.
    COIN_SPACE.replace_all(&text, "${1}${2}").into_owned()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::data::History;
    use crate::saved::{Listing, ListingRow, MidasDb, PriceRec, Scan, ScanItem};

    const NOW: i64 = 1_000_000;
    const AH: &str = "6933|1|Alliance";

    fn rec(min: f64, history: Vec<f64>, times: Vec<i64>) -> PriceRec {
        PriceRec {
            min,
            qty: 10.0,
            seen: NOW - 60,
            history,
            history_times: times,
            sample_time: None,
        }
    }

    /// Two herbs (one with a listing ladder), a group with an item and a saved search, one waiting scan.
    fn sample() -> Snapshot {
        let mut db = MidasDb {
            active_ah: Some(AH.into()),
            log: vec![
                "|cffff0000red|r line".into(),
                String::new(), // empty lines are dropped
            ],
            ..Default::default()
        };
        db.names.insert(2447, "Peacebloom".into());
        db.names.insert(785, "Mageroyal".into());
        db.names.insert(9999, "Never Priced".into());
        let items = db.prices.entry(AH.into()).or_default();
        items.insert(2447, rec(4000.0, vec![5000.0], vec![NOW - 86400]));
        items.insert(785, rec(2000.0, vec![2000.0], vec![NOW - 3600]));
        db.listings.entry(AH.into()).or_default().insert(
            2447,
            Listing {
                time: NOW - 60,
                kind: Some("commodity".into()),
                rows: vec![ListingRow {
                    price: 3900.0,
                    qty: 5.0,
                }],
            },
        );
        db.groups.push(Group {
            name: "Herbs".into(),
            created: Some(5),
            entries: vec![
                GroupEntry::Item { id: 2447 },
                GroupEntry::Item { id: 9999 },
                GroupEntry::Query {
                    text: "mageroyal".into(),
                },
            ],
        });
        let mut scan = Scan {
            time: NOW - 2 * 86400,
            realm: Some(AH.into()),
            rows: Some(1.0),
            mode: Some("full".into()),
            ..Scan::default()
        };
        scan.items.insert(
            2447,
            ScanItem {
                min: 4500.0,
                qty: Some(7.0),
                auctions: Some(2.0),
            },
        );
        db.scans.push(scan);
        Snapshot::from_data(Data::from_saved(vec![db], NOW))
    }

    /// The JSON the page would receive.
    fn json<T: Serialize>(value: &T) -> serde_json::Value {
        serde_json::to_value(value).unwrap()
    }

    #[test]
    fn state_uses_the_page_key_names() {
        let s = json(&sample().state(NOW as f64));
        assert_eq!(s["activeAH"], AH);
        assert_eq!(s["ahs"][0]["label"], "Alliance");
        assert_eq!(s["ahs"][0]["items"], 2);
        assert_eq!(s["scans"], 1);
        assert_eq!(s["archived"], 0);
        assert_eq!(s["lastScanTime"], NOW - 2 * 86400);
        assert_eq!(s["groups"][0], "Herbs");
        assert_eq!(s["ingest"], false);
    }

    #[test]
    fn search_rows_use_short_keys() {
        let r = json(&sample().search("peace", None, "name", false, 200, NOW as f64));
        assert_eq!(r["total"], 1);
        let row = &r["rows"][0];
        assert_eq!(
            (row["id"].as_u64(), row["m"].as_f64()),
            (Some(2447), Some(4000.0))
        );
        assert_eq!(row["q"], 10.0);
        assert_eq!(row["t"], NOW - 60);
        assert!(
            row.get("min").is_none(),
            "Rust field names must not leak into JSON"
        );
    }

    #[test]
    fn search_limit_is_capped() {
        let r = sample().search("", None, "mv", true, usize::MAX, NOW as f64);
        assert_eq!(r.rows.len(), 2);
    }

    #[test]
    fn item_has_points_scans_listings_and_groups() {
        let it = sample().item(2447, NOW as f64);
        assert_eq!(it.name.as_deref(), Some("Peacebloom"));
        assert_eq!(it.groups, vec!["Herbs"]);
        let ah = &it.ahs[0];
        assert_eq!(ah.min, Some(4000.0));
        assert_eq!(ah.mv, Some(5000.0));
        // Points: the scan (2 days ago), the history sample (1 day ago), the current price.
        let times: Vec<i64> = ah.points.iter().map(|p| p.time).collect();
        assert_eq!(times, vec![NOW - 2 * 86400, NOW - 86400, NOW - 60]);
        assert_eq!(ah.scans.len(), 1);
        assert_eq!(
            (ah.scans[0].price, ah.scans[0].auctions),
            (Some(4500.0), Some(2.0))
        );
        let l = json(&it.listings[0]);
        assert_eq!(l["kind"], "commodity");
        assert_eq!(l["rows"][0]["p"], 3900.0);
    }

    #[test]
    fn unknown_item_is_empty_not_an_error() {
        let it = sample().item(1, NOW as f64);
        assert!(it.ahs.is_empty() && it.listings.is_empty() && it.groups.is_empty());
        assert_eq!(it.name, None);
    }

    #[test]
    fn groups_list_items_with_and_without_prices() {
        let g = sample().groups(None, NOW as f64);
        assert_eq!(g.ah.as_deref(), Some(AH));
        let herbs = &g.groups[0];
        assert_eq!(herbs.queries, vec!["mageroyal"]);
        let names: Vec<_> = herbs
            .items
            .iter()
            .map(|r| r.name.as_deref().unwrap())
            .collect();
        assert_eq!(names, vec!["Mageroyal", "Never Priced", "Peacebloom"]);
        // The unpriced item has only an ID and a name; its numbers are null in JSON.
        assert_eq!(json(&herbs.items[1])["m"], serde_json::Value::Null);
    }

    #[test]
    fn scans_newest_first() {
        let mut h = History::default();
        for t in [100, 300, 200] {
            h.add_scan(&Scan {
                time: t,
                ..Scan::default()
            });
        }
        let snap = Snapshot::from_data(Data::new(MidasDb::default(), h, NOW));
        let times: Vec<i64> = snap.scans().iter().map(|s| s.time).collect();
        assert_eq!(times, vec![300, 200, 100]);
    }

    #[test]
    fn logs_are_plain_text() {
        let logs = json(&sample().logs());
        assert_eq!(logs["log"], serde_json::json!(["red line"]));
        assert_eq!(logs["postLog"], serde_json::json!([]));
    }

    #[test]
    fn plain_strips_codes() {
        // The same line as test_portal.py's "plain" check.
        let line = r"31|TInterface\MoneyFrame\UI-SilverIcon:0:0:2:0|t 49|TInterface\MoneyFrame\UI-CopperIcon:0:0:2:0|t |cffff0000x|r";
        assert_eq!(plain(line), "31s 49c x");
        assert_eq!(plain(r"5|TInterface\MoneyFrame\UI-GoldIcon:0|t"), "5g");
        // A space between the number and the coin is dropped too (the last step of `plain`).
        assert_eq!(
            plain(
                r"5 |TInterface\MoneyFrame\UI-GoldIcon:0|t 20 |TInterface\MoneyFrame\UI-SilverIcon:0|t"
            ),
            "5g 20s"
        );
        assert_eq!(
            plain("|TInterface\\Icons\\Herb:0|tPeacebloom"),
            "Peacebloom"
        );
        assert_eq!(plain("no codes"), "no codes");
    }

    #[test]
    fn portal_reloads_when_a_file_changes() {
        // A real folder laid out like the game's: <wow>/WTF/Account/A/SavedVariables/Midas.lua.
        let wow = std::env::temp_dir().join(format!("midas-portal-test-{}", std::process::id()));
        let sv = wow.join("WTF/Account/A/SavedVariables");
        std::fs::create_dir_all(&sv).unwrap();
        let file = sv.join("Midas.lua");
        std::fs::write(&file, r#"MidasDB = { names = { [1] = "One" } }"#).unwrap();

        let mut portal = Portal::new(wow.clone(), wow.join("none.sqlite"), ArchiveMode::ReadOnly);
        assert!(
            !portal.files_changed(),
            "nothing loaded yet, so nothing to refresh"
        );
        assert_eq!(portal.current().data.db.names.len(), 1);
        assert!(!portal.files_changed());

        // Write a new version and move its time forward (file times can be too coarse to see the change).
        std::fs::write(
            &file,
            r#"MidasDB = { names = { [1] = "One", [2] = "Two" } }"#,
        )
        .unwrap();
        let later = SystemTime::now() + std::time::Duration::from_secs(5);
        std::fs::File::options()
            .write(true)
            .open(&file)
            .unwrap()
            .set_modified(later)
            .unwrap();
        assert!(portal.files_changed());
        assert_eq!(
            portal.current().data.db.names.len(),
            2,
            "should notice the new file"
        );

        std::fs::remove_dir_all(&wow).unwrap();
    }
}
