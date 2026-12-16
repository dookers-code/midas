//! Price sync between accounts (#28). Each WoW account has its own `Midas.lua`, and the addon only reads its
//! own, so a second account starts with no price history. This merges the price data of every account's file
//! and writes it back into each one.
//!
//! - **Which AHs are the same.** Prices are kept per AH key (`"6933|1|Alliance"`). Two keys are the same
//!   auction house when they're the same key, or when their scans agree: same mode and faction, and at least
//!   half of the items above 10s that both scanned within an hour have the identical lowest price (100 items
//!   at least). Connected servers share one auction house but keep their own server ID in the key.
//! - **Merging an item** follows the addon's rules (`Midas/Prices.lua`): samples combined by time, at most 14,
//!   at least 6 hours apart (a later sample inside that gap replaces the value, as a rescan does); the latest
//!   price, quantity and time from whichever record is newer; items unseen for 30 days dropped.
//! - **Writing** never happens while WoW runs (it rewrites every account's file when you log out, which would
//!   undo the sync). Each file is backed up, the whole `MidasDB` is written in the game's own format to a
//!   temporary file, read back and compared value by value, and only then renamed over the original.

use std::collections::{BTreeMap, HashMap};
use std::io::Write as _;
use std::path::{Path, PathBuf};

use mlua::{Lua, LuaOptions, StdLib, Table, Value};
use serde::Serialize;

use crate::saved::{self, ItemId};

pub const MAX_SAMPLES: usize = 14;
pub const SAMPLE_GAP: i64 = 6 * 3600;
pub const EXPIRE: i64 = 30 * 86400;
/// Evidence that two keys are one auction house: items compared, at least.
pub const MIN_COMPARED: usize = 100;

// ------------------------------------------------------------------------------------------------
// One item's price record, as plain Rust
// ------------------------------------------------------------------------------------------------

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Sample {
    /// When it was taken; `None` for samples saved before the addon kept times (they come first).
    pub t: Option<i64>,
    pub v: f64,
}

/// `MidasDB.prices[ahKey][itemID]`: `m` latest lowest price, `q` quantity, `t` last seen, `st` time of the
/// newest sample, and the samples (`h` with their times in `ht`).
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Rec {
    pub m: Option<f64>,
    pub q: Option<f64>,
    pub t: i64,
    pub st: Option<i64>,
    pub samples: Vec<Sample>,
}

/// Merge two records of the same item on the same auction house. Doing it again with either record changes
/// nothing, so syncing twice is harmless.
pub fn merge(a: &Rec, b: &Rec) -> Rec {
    let newer = if b.t > a.t { b } else { a };
    // Samples without a time can't be placed among the others: keep the newer record's.
    let mut out: Vec<Sample> = newer
        .samples
        .iter()
        .filter(|s| s.t.is_none())
        .copied()
        .collect();
    let mut timed: Vec<Sample> = a
        .samples
        .iter()
        .chain(&b.samples)
        .filter(|s| s.t.is_some())
        .copied()
        .collect();
    timed.sort_by_key(|s| s.t);
    // The same sample in both (after an earlier sync) counts once.
    timed.dedup_by_key(|s| s.t);
    let mut kept: Vec<Sample> = Vec::new();
    for s in timed {
        match kept.last_mut() {
            // Inside the gap: like a rescan, the later value replaces the earlier one, keeping its time.
            Some(last) if s.t.unwrap_or(0) - last.t.unwrap_or(0) < SAMPLE_GAP => last.v = s.v,
            _ => kept.push(s),
        }
    }
    out.extend(kept);
    if out.len() > MAX_SAMPLES {
        out.drain(..out.len() - MAX_SAMPLES); // drop the oldest
    }
    Rec {
        m: newer.m,
        q: newer.q,
        t: newer.t,
        st: out.iter().rev().find_map(|s| s.t).or(newer.st),
        samples: out,
    }
}

/// Merge whole price tables: every item of both, each merged, those unseen for 30 days dropped.
pub fn merge_tables(
    a: &HashMap<ItemId, Rec>,
    b: &HashMap<ItemId, Rec>,
    now: i64,
) -> HashMap<ItemId, Rec> {
    let mut out: HashMap<ItemId, Rec> = HashMap::new();
    for (&id, rec) in a.iter().chain(b) {
        // A record seen once still goes through `merge` (with itself), so it comes out in the same shape
        // as merged ones (`st` filled in, duplicates gone) and a second sync finds nothing to change.
        let merged = merge(out.get(&id).unwrap_or(rec), rec);
        out.insert(id, merged);
    }
    out.retain(|_, r| now - r.t <= EXPIRE);
    out
}

// ------------------------------------------------------------------------------------------------
// Are two AH keys one auction house?
// ------------------------------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize)]
pub struct Link {
    pub a: String,
    pub b: String,
    /// Items above 10s with 20+ listed that both scanned within an hour, and how many had the same lowest price.
    pub compared: usize,
    pub identical: usize,
    pub same: bool,
    /// One auction house because an earlier sync saw them match (stored in `midas.sqlite`), not today's scans.
    pub remembered: bool,
}

impl Link {
    /// What the link means, in words: `midas sync` prints it and the app's Sync box shows it.
    pub fn verdict(&self) -> &'static str {
        if self.remembered {
            "one auction house (seen to match by an earlier sync)"
        } else if self.same {
            "one auction house"
        } else if self.compared < MIN_COMPARED {
            "kept apart: too few items to tell (scan on both within an hour of each other, then sync)"
        } else {
            "kept apart"
        }
    }
}

/// `"6933|1|Alliance"` -> `("6933", "1|Alliance")`.
fn split_key(key: &str) -> (&str, &str) {
    key.split_once('|').unwrap_or((key, ""))
}

pub fn compare(a: &str, ta: &HashMap<ItemId, Rec>, b: &str, tb: &HashMap<ItemId, Rec>) -> Link {
    let (mut compared, mut identical) = (0, 0);
    for (id, ra) in ta {
        let Some(rb) = tb.get(id) else { continue };
        let (Some(ma), Some(mb)) = (ra.m, rb.m) else {
            continue;
        };
        let busy = ra.q.unwrap_or(0.0) >= 20.0 && rb.q.unwrap_or(0.0) >= 20.0;
        if (ra.t - rb.t).abs() > 3600 || !busy || ma < 1000.0 {
            continue;
        }
        compared += 1;
        if ma == mb {
            identical += 1;
        }
    }
    let same =
        split_key(a).1 == split_key(b).1 && compared >= MIN_COMPARED && identical * 2 >= compared;
    Link {
        a: a.into(),
        b: b.into(),
        compared,
        identical,
        same,
        remembered: false,
    }
}

/// Group AH keys into auction houses. `tables` has one price table per key (already merged across files).
/// Returns each key's group (sorted keys), and the comparisons made.
/// `known` are pairs an earlier sync found to be one auction house: they stay linked even when today's scans
/// can't show it (the two accounts' last scans more than an hour apart).
pub fn group_keys(
    tables: &BTreeMap<String, HashMap<ItemId, Rec>>,
    known: &[(String, String)],
) -> (HashMap<String, Vec<String>>, Vec<Link>) {
    let keys: Vec<&String> = tables.keys().collect();
    // Union-find in its simplest form: each key points at its group's first key.
    let mut root: Vec<usize> = (0..keys.len()).collect();
    fn find(root: &mut [usize], i: usize) -> usize {
        // A nested `fn` can't see the surrounding variables (unlike a closure), so `root` is passed in.
        if root[i] == i {
            i
        } else {
            let r = find(root, root[i]);
            root[i] = r;
            r
        }
    }
    let mut links = Vec::new();
    for i in 0..keys.len() {
        for j in i + 1..keys.len() {
            if split_key(keys[i]).1 != split_key(keys[j]).1 {
                continue; // a different mode or faction is never the same auction house
            }
            let mut link = compare(keys[i], &tables[keys[i]], keys[j], &tables[keys[j]]);
            let pair = |x: &String, y: &String| known.iter().any(|(a, b)| a == x && b == y);
            if !link.same && (pair(keys[i], keys[j]) || pair(keys[j], keys[i])) {
                link.same = true;
                link.remembered = true;
            }
            if link.same {
                let (ri, rj) = (find(&mut root, i), find(&mut root, j));
                root[rj] = ri;
            }
            links.push(link);
        }
    }
    let mut groups: HashMap<usize, Vec<String>> = HashMap::new();
    for (i, key) in keys.iter().enumerate() {
        let r = find(&mut root, i);
        groups.entry(r).or_default().push((*key).clone());
    }
    let mut out = HashMap::new();
    for members in groups.into_values() {
        for k in &members {
            out.insert(k.clone(), members.clone());
        }
    }
    (out, links)
}

// ------------------------------------------------------------------------------------------------
// Lua tables in and out
// ------------------------------------------------------------------------------------------------

fn num(v: &Value) -> Option<f64> {
    match v {
        Value::Integer(i) => Some(*i as f64),
        Value::Number(n) => Some(*n),
        _ => None,
    }
}

fn read_rec(t: &Table) -> mlua::Result<Rec> {
    let get = |k: &str| t.raw_get::<Value>(k).map(|v| num(&v));
    let mut samples = Vec::new();
    if let Value::Table(h) = t.raw_get::<Value>("h")? {
        let ht = match t.raw_get::<Value>("ht")? {
            Value::Table(ht) => Some(ht),
            _ => None,
        };
        for i in 1..=h.raw_len() {
            let Some(v) = num(&h.raw_get::<Value>(i)?) else {
                continue;
            };
            let time = match &ht {
                Some(ht) => num(&ht.raw_get::<Value>(i)?).map(|x| x as i64),
                None => None,
            };
            samples.push(Sample { t: time, v });
        }
    }
    Ok(Rec {
        m: get("m")?,
        q: get("q")?,
        t: get("t")?.map_or(0, |x| x as i64),
        st: get("st")?.map(|x| x as i64),
        samples,
    })
}

/// A number the way the game would store it: a whole number as an integer, so it's written without ".0".
fn lua_num(x: f64) -> Value {
    if x.fract() == 0.0 && x.abs() < 9.0e15 {
        Value::Integer(x as i64)
    } else {
        Value::Number(x)
    }
}

fn rec_table(lua: &Lua, r: &Rec) -> mlua::Result<Table> {
    let t = lua.create_table()?;
    if let Some(m) = r.m {
        t.raw_set("m", lua_num(m))?;
    }
    if let Some(q) = r.q {
        t.raw_set("q", lua_num(q))?;
    }
    t.raw_set("t", r.t)?;
    if let Some(st) = r.st {
        t.raw_set("st", st)?;
    }
    let h = lua.create_table()?;
    let ht = lua.create_table()?;
    for (i, s) in r.samples.iter().enumerate() {
        h.raw_set(i + 1, lua_num(s.v))?;
        if let Some(time) = s.t {
            ht.raw_set(i + 1, time)?;
        }
    }
    t.raw_set("h", h)?;
    t.raw_set("ht", ht)?;
    Ok(t)
}

/// Copy a value from one Lua into another (tables are per Lua; strings and numbers are copied as they are).
fn copy_into(lua: &Lua, v: &Value) -> mlua::Result<Value> {
    Ok(match v {
        Value::String(s) => Value::String(lua.create_string(s.as_bytes())?),
        Value::Table(t) => {
            let out = lua.create_table()?;
            for pair in t.pairs::<Value, Value>() {
                let (k, v) = pair?;
                out.raw_set(copy_into(lua, &k)?, copy_into(lua, &v)?)?;
            }
            Value::Table(out)
        }
        other => other.clone(),
    })
}

/// Write a value in the game's own SavedVariables format: one entry per line, the list part as plain
/// values, every other key as `[key] = value`, CRLF line ends. Keys are sorted so the output is stable.
pub fn write_value(out: &mut Vec<u8>, v: &Value) -> mlua::Result<()> {
    match v {
        Value::Nil => out.extend_from_slice(b"nil"),
        Value::Boolean(b) => out.extend_from_slice(if *b { b"true" } else { b"false" }),
        Value::Integer(i) => write!(out, "{i}").map_err(mlua::Error::external)?,
        Value::Number(n) => write_number(out, *n),
        Value::String(s) => write_string(out, &s.as_bytes()),
        Value::Table(t) => {
            out.extend_from_slice(b"{\r\n");
            let n = t.raw_len();
            for i in 1..=n {
                write_value(out, &t.raw_get::<Value>(i)?)?;
                out.extend_from_slice(b",\r\n");
            }
            let mut rest: Vec<(Value, Value)> = Vec::new();
            for pair in t.pairs::<Value, Value>() {
                let (k, v) = pair?;
                let in_list = matches!(k, Value::Integer(i) if i >= 1 && (i as usize) <= n);
                if !in_list {
                    rest.push((k, v));
                }
            }
            rest.sort_by(|(a, _), (b, _)| key_order(a, b));
            for (k, v) in rest {
                out.push(b'[');
                write_value(out, &k)?;
                out.extend_from_slice(b"] = ");
                write_value(out, &v)?;
                out.extend_from_slice(b",\r\n");
            }
            out.push(b'}');
        }
        other => {
            return Err(mlua::Error::external(format!(
                "can't save a {}",
                other.type_name()
            )))
        }
    }
    Ok(())
}

/// Numbers first (ascending), then strings (byte order).
fn key_order(a: &Value, b: &Value) -> std::cmp::Ordering {
    use std::cmp::Ordering::*;
    match (num(a), num(b)) {
        (Some(x), Some(y)) => x.total_cmp(&y),
        (Some(_), None) => Less,
        (None, Some(_)) => Greater,
        (None, None) => match (a, b) {
            (Value::String(x), Value::String(y)) => x.as_bytes().cmp(&y.as_bytes()),
            _ => Equal,
        },
    }
}

fn write_number(out: &mut Vec<u8>, n: f64) {
    if n.is_nan() {
        out.extend_from_slice(b"0/0");
    } else if n.is_infinite() {
        out.extend_from_slice(if n > 0.0 { b"1/0" } else { b"-1/0" });
    } else {
        // Rust's `{}` for f64 prints the shortest text that reads back as exactly the same number.
        let _ = write!(out, "{n}");
    }
}

fn write_string(out: &mut Vec<u8>, s: &[u8]) {
    out.push(b'"');
    for &c in s {
        match c {
            b'"' => out.extend_from_slice(b"\\\""),
            b'\\' => out.extend_from_slice(b"\\\\"),
            b'\n' => out.extend_from_slice(b"\\n"),
            b'\r' => out.extend_from_slice(b"\\r"),
            // Other control characters as a decimal escape, three digits so a following digit can't join it.
            c if c < 32 || c == 127 => {
                let _ = write!(out, "\\{c:03}");
            }
            c => out.push(c),
        }
    }
    out.push(b'"');
}

/// A table key as plain Rust, so values from two different Lua instances can be compared.
/// `derive(Ord)` gives the `BTreeMap` below a sort order.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub enum Key {
    Bool(bool),
    Int(i64),
    /// A key with a fraction, by its bits (an `f64` isn't `Ord`; its bits are).
    Float(u64),
    Str(Vec<u8>),
}

/// A Lua value as plain Rust: no ties to the Lua it came from.
#[derive(Debug, Clone, PartialEq)]
pub enum Plain {
    Nil,
    Bool(bool),
    /// Every number as `f64`, so `30` and `30.0` compare equal, as in Lua.
    Num(f64),
    Str(Vec<u8>),
    Table(BTreeMap<Key, Plain>),
}

pub fn plain(v: &Value) -> mlua::Result<Plain> {
    Ok(match v {
        Value::Nil => Plain::Nil,
        Value::Boolean(b) => Plain::Bool(*b),
        Value::Integer(i) => Plain::Num(*i as f64),
        Value::Number(n) => Plain::Num(*n),
        Value::String(s) => Plain::Str(s.as_bytes().to_vec()),
        Value::Table(t) => {
            let mut map = BTreeMap::new();
            for pair in t.pairs::<Value, Value>() {
                let (k, v) = pair?;
                let key = match &k {
                    Value::Boolean(b) => Key::Bool(*b),
                    Value::String(s) => Key::Str(s.as_bytes().to_vec()),
                    other => match num(other) {
                        Some(x) if x.fract() == 0.0 => Key::Int(x as i64),
                        Some(x) => Key::Float(x.to_bits()),
                        None => {
                            return Err(mlua::Error::external(format!(
                                "a {} key",
                                other.type_name()
                            )))
                        }
                    },
                };
                map.insert(key, plain(&v)?);
            }
            Plain::Table(map)
        }
        other => {
            return Err(mlua::Error::external(format!(
                "can't compare a {}",
                other.type_name()
            )))
        }
    })
}

/// Lua's own idea of equal: numbers by value (`30 == 30.0`), strings by bytes, tables entry by entry. Works
/// across two Lua instances.
pub fn same_value(a: &Value, b: &Value) -> mlua::Result<bool> {
    Ok(plain(a)? == plain(b)?)
}

fn new_lua() -> mlua::Result<Lua> {
    Lua::new_with(StdLib::NONE, LuaOptions::default())
}

/// Run a SavedVariables file and return its `MidasDB` table.
fn run(lua: &Lua, source: &[u8], name: &str) -> mlua::Result<Table> {
    lua.load(source).set_name(name).exec()?;
    lua.globals().get::<Table>("MidasDB")
}

/// The whole file's text for a `MidasDB` table.
pub fn file_text(db: &Table) -> mlua::Result<Vec<u8>> {
    let mut out = b"\r\nMidasDB = ".to_vec();
    write_value(&mut out, &Value::Table(db.clone()))?;
    out.extend_from_slice(b"\r\n");
    Ok(out)
}

// ------------------------------------------------------------------------------------------------
// The sync
// ------------------------------------------------------------------------------------------------

/// One account's file, run in its own Lua.
struct Loaded {
    path: PathBuf,
    lua: Lua,
    db: Table,
    prices: BTreeMap<String, HashMap<ItemId, Rec>>,
}

fn load(path: &Path) -> Result<Loaded, String> {
    let source = std::fs::read(path).map_err(|e| format!("{}: {e}", path.display()))?;
    let lua = new_lua().map_err(|e| e.to_string())?;
    let db = run(&lua, &source, &path.display().to_string())
        .map_err(|e| format!("{}: {e}", path.display()))?;
    let mut prices = BTreeMap::new();
    if let Value::Table(all) = db.raw_get::<Value>("prices").map_err(|e| e.to_string())? {
        for pair in all.pairs::<String, Table>() {
            let (key, items) = pair.map_err(|e| e.to_string())?;
            let mut table = HashMap::new();
            for item in items.pairs::<Value, Table>() {
                let (id, rec) = item.map_err(|e| e.to_string())?;
                if let Some(id) = num(&id) {
                    table.insert(id as ItemId, read_rec(&rec).map_err(|e| e.to_string())?);
                }
            }
            prices.insert(key, table);
        }
    }
    Ok(Loaded {
        path: path.to_path_buf(),
        lua,
        db,
        prices,
    })
}

#[derive(Debug, Clone, Default, Serialize)]
pub struct KeySync {
    pub key: String,
    /// The keys whose data it gets (itself included).
    pub from: Vec<String>,
    pub before: usize,
    pub after: usize,
    /// Items it didn't have, and items whose record changes.
    pub added: usize,
    pub updated: usize,
}

#[derive(Debug, Clone, Default, Serialize)]
pub struct FileSync {
    pub path: PathBuf,
    pub account: String,
    pub keys: Vec<KeySync>,
    pub names_added: usize,
    pub vendor_changed: usize,
}

#[derive(Debug, Clone, Default, Serialize)]
pub struct SyncReport {
    pub links: Vec<Link>,
    pub files: Vec<FileSync>,
    /// Whether the files were written (false for a dry run).
    pub written: bool,
    /// Backup of each written file.
    pub backups: Vec<PathBuf>,
}

/// Work out the sync for these files, and write it if `write` is set (never while WoW is running).
pub fn sync(
    files: &[PathBuf],
    now: i64,
    write: bool,
    known: &[(String, String)],
) -> Result<SyncReport, String> {
    if write && !WRITE_WITHOUT_GAME_CHECK.with(|f| f.get()) && wow_running() {
        return Err("WoW is running: quit the game first (it rewrites Midas.lua when you log out, undoing the sync)".into());
    }
    let loaded: Vec<Loaded> = files.iter().map(|p| load(p)).collect::<Result<_, _>>()?;

    // One table per key across every file, then group the keys into auction houses.
    let mut per_key: BTreeMap<String, HashMap<ItemId, Rec>> = BTreeMap::new();
    for l in &loaded {
        for (key, table) in &l.prices {
            let merged = match per_key.get(key) {
                Some(old) => merge_tables(old, table, now),
                None => merge_tables(table, &HashMap::new(), now),
            };
            per_key.insert(key.clone(), merged);
        }
    }
    let (groups, links) = group_keys(&per_key, known);
    let mut per_group: HashMap<Vec<String>, HashMap<ItemId, Rec>> = HashMap::new();
    for members in groups.values() {
        if per_group.contains_key(members) {
            continue;
        }
        let mut table = HashMap::new();
        for k in members {
            table = merge_tables(&table, &per_key[k], now);
        }
        per_group.insert(members.clone(), table);
    }

    // Names and vendor prices from every file.
    let mut names: BTreeMap<i64, Value> = BTreeMap::new();
    let mut vendor: BTreeMap<i64, (f64, i64, Value)> = BTreeMap::new();
    for l in &loaded {
        if let Ok(Value::Table(t)) = l.db.raw_get::<Value>("names") {
            for (k, v) in t.pairs::<Value, Value>().flatten() {
                if let (Some(id), Value::String(_)) = (num(&k), &v) {
                    names.entry(id as i64).or_insert(v);
                }
            }
        }
        if let Ok(Value::Table(t)) = l.db.raw_get::<Value>("vendor") {
            for (k, v) in t.pairs::<Value, Value>().flatten() {
                let (Some(id), Value::Table(rec)) = (num(&k), &v) else {
                    continue;
                };
                let p = num(&rec.raw_get::<Value>("p").unwrap_or(Value::Nil)).unwrap_or(f64::MAX);
                let t = num(&rec.raw_get::<Value>("t").unwrap_or(Value::Nil)).unwrap_or(0.0) as i64;
                // The cheaper merchant wins (as Vendor.lua keeps it); between equal prices, the newer.
                let better = vendor
                    .get(&(id as i64))
                    .is_none_or(|(op, ot, _)| p < *op || (p == *op && t > *ot));
                if better {
                    vendor.insert(id as i64, (p, t, v.clone()));
                }
            }
        }
    }

    let mut report = SyncReport {
        links,
        written: write,
        ..SyncReport::default()
    };
    for l in &loaded {
        let mut fs = FileSync {
            path: l.path.clone(),
            account: saved::account_of(&l.path),
            ..FileSync::default()
        };
        let prices_t: Table = match l.db.raw_get::<Value>("prices").map_err(|e| e.to_string())? {
            Value::Table(t) => t,
            _ => continue, // never scanned on this account: no AH key to fill
        };
        for (key, own) in &l.prices {
            let members = &groups[key];
            let merged = &per_group[members];
            let mut ks = KeySync {
                key: key.clone(),
                from: members.clone(),
                before: own.len(),
                after: merged.len(),
                ..KeySync::default()
            };
            let items = l.lua.create_table().map_err(|e| e.to_string())?;
            for (id, rec) in merged {
                match own.get(id) {
                    None => ks.added += 1,
                    Some(o) if o != rec => ks.updated += 1,
                    _ => {}
                }
                items
                    .raw_set(*id, rec_table(&l.lua, rec).map_err(|e| e.to_string())?)
                    .map_err(|e| e.to_string())?;
            }
            prices_t
                .raw_set(key.as_str(), items)
                .map_err(|e| e.to_string())?;
            fs.keys.push(ks);
        }
        let set = |field: &str,
                   from: &mut dyn Iterator<Item = (i64, &Value)>,
                   count: &mut usize|
         -> Result<(), String> {
            let t: Table = match l.db.raw_get::<Value>(field).map_err(|e| e.to_string())? {
                Value::Table(t) => t,
                _ => {
                    let t = l.lua.create_table().map_err(|e| e.to_string())?;
                    l.db.raw_set(field, &t).map_err(|e| e.to_string())?;
                    t
                }
            };
            for (id, v) in from {
                let old: Value = t.raw_get(id).map_err(|e| e.to_string())?;
                if !same_value(&old, v).map_err(|e| e.to_string())? {
                    t.raw_set(id, copy_into(&l.lua, v).map_err(|e| e.to_string())?)
                        .map_err(|e| e.to_string())?;
                    *count += 1;
                }
            }
            Ok(())
        };
        let mut n = 0;
        set("names", &mut names.iter().map(|(k, v)| (*k, v)), &mut n)?;
        fs.names_added = n;
        let mut n = 0;
        set(
            "vendor",
            &mut vendor.iter().map(|(k, (_, _, v))| (*k, v)),
            &mut n,
        )?;
        fs.vendor_changed = n;

        if write {
            report.backups.push(replace_file(&l.path, &l.db)?);
        }
        report.files.push(fs);
    }
    Ok(report)
}

/// Back up `path`, write `db` to a temporary file, check it reads back as exactly `db`, then put it in place.
/// Returns the backup's path.
pub fn replace_file(path: &Path, db: &Table) -> Result<PathBuf, String> {
    let text = file_text(db).map_err(|e| e.to_string())?;
    let with_ext = |ext: &str| {
        let mut p = path.as_os_str().to_owned();
        p.push(ext);
        PathBuf::from(p)
    };
    let (tmp, backup) = (with_ext(".midas-sync.tmp"), with_ext(".midas-sync.bak"));
    std::fs::write(&tmp, &text).map_err(|e| format!("{}: {e}", tmp.display()))?;
    // Read it back in a fresh Lua: every value must be the same as the one we meant to write.
    let check = new_lua().and_then(|lua| {
        run(&lua, &text, "check")
            .and_then(|back| same_value(&Value::Table(back), &Value::Table(db.clone())))
    });
    match check {
        Ok(true) => {}
        Ok(false) => {
            return Err(format!(
                "{}: the written file doesn't read back the same; nothing replaced",
                tmp.display()
            ))
        }
        Err(e) => return Err(format!("{}: {e}; nothing replaced", tmp.display())),
    }
    // And the app must still be able to load it.
    saved::parse(&text, &tmp).map_err(|e| format!("{e}; nothing replaced"))?;
    std::fs::copy(path, &backup).map_err(|e| format!("backup {}: {e}", backup.display()))?;
    // `rename` replaces the original in one step: a crash leaves either the old file or the new, never half.
    std::fs::rename(&tmp, path).map_err(|e| format!("{}: {e}", path.display()))?;
    Ok(backup)
}

/// Is the game running? (Windows only; elsewhere, where the game can't run, always false.)
pub fn wow_running() -> bool {
    if !cfg!(windows) {
        return false;
    }
    let mut cmd = std::process::Command::new("tasklist");
    cmd.args(["/FI", "IMAGENAME eq Wow*", "/NH"]);
    // The desktop app has no console, so Windows would open one for `tasklist` and close it again: a
    // black window flashing up. CREATE_NO_WINDOW stops that. `#[cfg(windows)]` compiles the block only
    // on Windows, where the `CommandExt` trait (and its `creation_flags` method) exists.
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }
    cmd.output()
        .map(|o| {
            String::from_utf8_lossy(&o.stdout)
                .to_lowercase()
                .contains("wow")
        })
        // If we can't tell, assume it runs: refusing to write is the safe mistake.
        .unwrap_or(true)
}

/// Pairs of AH keys an earlier sync found to be one auction house.
pub fn known_links(con: &rusqlite::Connection) -> rusqlite::Result<Vec<(String, String)>> {
    let mut stmt = con.prepare("SELECT a, b FROM ah_links")?;
    let rows = stmt.query_map([], |row| Ok((row.get(0)?, row.get(1)?)))?;
    rows.collect()
}

/// Store the pairs today's scans show are one auction house, so later syncs keep them linked.
pub fn remember_links(
    con: &rusqlite::Connection,
    links: &[Link],
    now: i64,
) -> rusqlite::Result<usize> {
    let mut stored = 0;
    for l in links.iter().filter(|l| l.same && !l.remembered) {
        stored += con.execute(
            "INSERT OR REPLACE INTO ah_links(a, b, compared, identical, t) VALUES (?1, ?2, ?3, ?4, ?5)",
            rusqlite::params![l.a, l.b, l.compared as i64, l.identical as i64, now],
        )?;
    }
    Ok(stored)
}

/// A sync as `midas sync` and the app's Sync box run it.
#[derive(Debug, Clone, Serialize)]
pub struct SyncRun {
    pub report: SyncReport,
    /// [`Link::verdict`] for each of `report.links`, in the same order.
    pub verdicts: Vec<&'static str>,
    /// The game is running: a write would be refused (and the page says so before you try).
    pub game_running: bool,
    /// Something that went wrong without stopping the sync (storing the links).
    pub warning: Option<String>,
}

/// Find every account's `Midas.lua` under the game folder `wow`, sync them (writing only if `write`), and
/// remember the links in the archive at `db`, so they hold next time even if the scans are far apart.
pub fn run_all(wow: &Path, db: &Path, now: i64, write: bool) -> Result<SyncRun, String> {
    let files = saved::saved_files(wow);
    if files.len() < 2 {
        return Err(format!(
            "found {} Midas.lua file(s) under {}: a sync needs two accounts",
            files.len(),
            wow.display()
        ));
    }
    let con = crate::archive::open(db).map_err(|e| format!("{}: {e}", db.display()))?;
    let known = known_links(&con).unwrap_or_default();
    let report = sync(&files, now, write, &known)?;
    let warning = remember_links(&con, &report.links, now)
        .err()
        .map(|e| format!("couldn't store the links in {}: {e}", db.display()));
    Ok(SyncRun {
        verdicts: report.links.iter().map(Link::verdict).collect(),
        game_running: wow_running(),
        warning,
        report,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const H: i64 = 3600;

    fn s(t: i64, v: f64) -> Sample {
        Sample { t: Some(t), v }
    }

    fn rec(t: i64, m: f64, samples: Vec<Sample>) -> Rec {
        Rec {
            m: Some(m),
            q: Some(50.0),
            t,
            st: samples.last().and_then(|s| s.t),
            samples,
        }
    }

    #[test]
    fn samples_merge_by_time() {
        let a = rec(
            100 * H,
            10.0,
            vec![s(0, 10.0), s(24 * H, 11.0), s(100 * H, 10.0)],
        );
        let b = rec(90 * H, 20.0, vec![s(12 * H, 12.0), s(26 * H, 13.0)]);
        let m = merge(&a, &b);
        let got: Vec<(Option<i64>, f64)> = m.samples.iter().map(|x| (x.t, x.v)).collect();
        // 26 h is 2 h after 24 h: like a rescan, its value replaces the 24 h one (time kept)
        assert_eq!(
            got,
            vec![
                (Some(0), 10.0),
                (Some(12 * H), 12.0),
                (Some(24 * H), 13.0),
                (Some(100 * H), 10.0)
            ]
        );
        assert_eq!(
            (m.m, m.t, m.st),
            (Some(10.0), 100 * H, Some(100 * H)),
            "latest price and time from the newer"
        );
        assert_eq!(merge(&b, &a), m, "the order doesn't matter");
    }

    #[test]
    fn merging_again_changes_nothing() {
        let a = rec(
            100 * H,
            10.0,
            vec![s(0, 10.0), s(24 * H, 11.0), s(100 * H, 10.0)],
        );
        let b = rec(90 * H, 20.0, vec![s(12 * H, 12.0), s(26 * H, 13.0)]);
        let m = merge(&a, &b);
        assert_eq!(merge(&m, &a), m);
        assert_eq!(merge(&m, &b), m);
        assert_eq!(merge(&m, &m), m);
    }

    #[test]
    fn at_most_fourteen_samples_newest_kept() {
        let a = rec(
            30 * 8 * H,
            1.0,
            (0..10).map(|i| s(i * 8 * H, i as f64)).collect(),
        );
        let b = rec(
            30 * 8 * H,
            1.0,
            (10..30).map(|i| s(i * 8 * H, i as f64)).collect(),
        );
        let m = merge(&a, &b);
        assert_eq!(m.samples.len(), MAX_SAMPLES);
        assert_eq!((m.samples[0].v, m.samples[13].v), (16.0, 29.0));
    }

    #[test]
    fn untimed_samples_stay_in_front() {
        let mut a = rec(100 * H, 1.0, vec![s(50 * H, 5.0)]);
        a.samples.insert(0, Sample { t: None, v: 4.0 });
        let b = rec(10 * H, 1.0, vec![s(10 * H, 3.0)]);
        let m = merge(&a, &b);
        assert_eq!(m.samples[0], Sample { t: None, v: 4.0 });
        assert_eq!(m.samples.len(), 3);
    }

    #[test]
    fn tables_merge_and_expire() {
        let now = 40 * 86400;
        let a = HashMap::from([
            (1, rec(now, 1.0, vec![s(now, 1.0)])),
            (2, rec(now - 31 * 86400, 2.0, vec![])),
        ]);
        let b = HashMap::from([(3, rec(now, 3.0, vec![s(now, 3.0)]))]);
        let m = merge_tables(&a, &b, now);
        assert!(m.contains_key(&1) && m.contains_key(&3));
        assert!(!m.contains_key(&2), "unseen for 30 days");
    }

    /// Two price tables: `n` items above 10s, `same` of them at the same lowest price, seen at `ta` / `tb`.
    fn tables(n: u32, same: u32, ta: i64, tb: i64) -> (HashMap<ItemId, Rec>, HashMap<ItemId, Rec>) {
        let mut a = HashMap::new();
        let mut b = HashMap::new();
        for i in 0..n {
            a.insert(i, rec(ta, 5000.0 + f64::from(i), vec![]));
            b.insert(
                i,
                rec(
                    tb,
                    if i < same {
                        5000.0 + f64::from(i)
                    } else {
                        4000.0
                    },
                    vec![],
                ),
            );
        }
        (a, b)
    }

    #[test]
    fn connected_servers_are_recognised() {
        let (a, b) = tables(200, 130, 1000, 2000);
        assert!(compare("6923|1|Alliance", &a, "6933|1|Alliance", &b).same);
        let (a, b) = tables(200, 60, 1000, 2000);
        assert!(
            !compare("6923|1|Alliance", &a, "6933|1|Alliance", &b).same,
            "mostly different prices"
        );
        let (a, b) = tables(50, 50, 1000, 2000);
        assert!(
            !compare("6923|1|Alliance", &a, "6933|1|Alliance", &b).same,
            "too few items to tell"
        );
        let (a, b) = tables(200, 200, 1000, 1000 + 2 * 3600);
        assert_eq!(
            compare("6923|1|Alliance", &a, "6933|1|Alliance", &b).compared,
            0,
            "scans hours apart don't count"
        );
        let (a, b) = tables(200, 200, 1000, 2000);
        assert!(
            !compare("6923|1|Alliance", &a, "6933|1|Horde", &b).same,
            "another faction"
        );
    }

    #[test]
    fn keys_group_into_auction_houses() {
        let (a, b) = tables(200, 200, 1000, 2000);
        let mut all = BTreeMap::from([
            ("6923|1|Alliance".to_string(), a),
            ("6933|1|Alliance".to_string(), b),
        ]);
        all.insert(
            "7000|1|Alliance".into(),
            tables(200, 0, 1000, 1000)
                .1
                .into_iter()
                .map(|(k, mut r)| {
                    r.m = Some(1234.0);
                    (k, r)
                })
                .collect(),
        );
        let (groups, links) = group_keys(&all, &[]);
        assert_eq!(
            groups["6923|1|Alliance"],
            vec!["6923|1|Alliance", "6933|1|Alliance"]
        );
        assert_eq!(groups["7000|1|Alliance"], vec!["7000|1|Alliance"]);
        assert_eq!(links.len(), 3);
    }

    #[test]
    fn lua_round_trip() {
        let lua = new_lua().unwrap();
        let src = "MidasDB = { [\"names\"] = { [3041] = \"\\\"Mage-Eye\\\" Blunderbuss\", [5] = \"a\\nb\\\\c\\1x\" },\r\n\
                   list = { 1, 2.5, 1797388096, true, \"x\" }, nested = { a = { b = {} } }, f = 29.99995422363281, neg = -3 }";
        let db = run(&lua, src.as_bytes(), "src").unwrap();
        let text = file_text(&db).unwrap();
        // The Lua must outlive the tables it made, so it gets a name of its own.
        let lua2 = new_lua().unwrap();
        let back = run(&lua2, &text, "back").unwrap();
        assert!(same_value(&Value::Table(db), &Value::Table(back)).unwrap());
        let text = String::from_utf8(text).unwrap();
        assert!(
            text.contains("[3041] = \"\\\"Mage-Eye\\\" Blunderbuss\",\r\n"),
            "{text}"
        );
        assert!(
            text.contains("1797388096,\r\n") && text.contains("[\"f\"] = 29.99995422363281,"),
            "{text}"
        );
        assert!(
            text.contains("[\"nested\"] = {\r\n[\"a\"] = {\r\n[\"b\"] = {\r\n},"),
            "empty tables as the game writes them"
        );
    }

    #[test]
    fn records_round_trip_through_lua() {
        let lua = new_lua().unwrap();
        let mut r = rec(100, 5000.0, vec![s(10, 1.5), s(40000, 2.0)]);
        r.samples.insert(0, Sample { t: None, v: 7.0 });
        assert_eq!(read_rec(&rec_table(&lua, &r).unwrap()).unwrap(), r);
    }

    #[test]
    fn same_value_is_lua_equality() {
        assert!(same_value(&Value::Integer(30), &Value::Number(30.0)).unwrap());
        assert!(!same_value(&Value::Integer(30), &Value::Number(30.5)).unwrap());
        let lua = new_lua().unwrap();
        let a: Table = lua.load("return { x = 1, y = { 2 } }").eval().unwrap();
        let b: Table = lua
            .load("return { x = 1, y = { 2 }, z = 3 }")
            .eval()
            .unwrap();
        assert!(
            !same_value(&Value::Table(a.clone()), &Value::Table(b)).unwrap(),
            "an extra key"
        );
        assert!(same_value(&Value::Table(a.clone()), &Value::Table(a)).unwrap());
    }

    /// Two account folders in a temp dir: the sync gives each the other's prices, names and cheaper vendor
    /// price, backs up, and running it again changes nothing.
    #[test]
    fn sync_two_files() {
        let dir = std::env::temp_dir().join(format!("midas-sync-test-{}", std::process::id()));
        let file = |acct: &str| dir.join(acct).join("SavedVariables").join("Midas.lua");
        let now = 2_000_000;
        let one = format!(
            "MidasDB = {{ prices = {{ [\"6933|1|Alliance\"] = {{ [10] = {{ m = 100, q = 5, t = {now}, st = {now}, h = {{ 100 }}, ht = {{ {now} }} }} }} }},\r\n\
             names = {{ [10] = \"Peacebloom\" }}, vendor = {{ [3371] = {{ p = 20, s = 1, t = 5 }} }}, other = {{ kept = true }} }}"
        );
        let t2 = now - 86400;
        let two = format!(
            "MidasDB = {{ prices = {{ [\"6933|1|Alliance\"] = {{ [10] = {{ m = 90, q = 7, t = {t2}, st = {t2}, h = {{ 90 }}, ht = {{ {t2} }} }}, [11] = {{ m = 5, q = 1, t = {t2}, h = {{ 5 }}, ht = {{ {t2} }} }} }} }},\r\n\
             names = {{ [11] = \"Silverleaf\" }}, vendor = {{ [3371] = {{ p = 4, s = 5, t = 1 }} }} }}"
        );
        for (acct, text) in [("A#1", &one), ("A#2", &two)] {
            std::fs::create_dir_all(file(acct).parent().unwrap()).unwrap();
            std::fs::write(file(acct), text).unwrap();
        }
        let files = vec![file("A#1"), file("A#2")];
        let dry = sync(&files, now, false, &[]).unwrap();
        assert!(!dry.written && dry.backups.is_empty());
        assert_eq!(
            std::fs::read_to_string(file("A#1")).unwrap(),
            one,
            "a dry run writes nothing"
        );
        let k = &dry.files[0].keys[0];
        assert_eq!((k.before, k.after, k.added, k.updated), (1, 2, 1, 1));
        assert_eq!(
            (dry.files[0].names_added, dry.files[0].vendor_changed),
            (1, 1)
        );

        // Now really write, as `sync` does when the game is closed.
        let report = sync_write_for_test(&files, now);
        assert_eq!(report.backups.len(), 2);
        let db = saved::load_file(&file("A#1")).unwrap();
        let p = &db.prices["6933|1|Alliance"];
        assert_eq!(p[&10].history, vec![90.0, 100.0], "both accounts' samples");
        assert_eq!(p[&11].min, 5.0, "an item only the other account saw");
        assert_eq!(db.names[&11], "Silverleaf");
        let raw = std::fs::read_to_string(file("A#1")).unwrap();
        assert!(raw.contains("[\"kept\"] = true"), "everything else is kept");
        assert!(file("A#1").with_extension("lua.midas-sync.bak").exists());
        assert_eq!(
            std::fs::read_to_string(file("A#1").with_extension("lua.midas-sync.bak")).unwrap(),
            one
        );

        let again = sync(&files, now, false, &[]).unwrap();
        for f in &again.files {
            assert_eq!(
                (
                    f.keys[0].added,
                    f.keys[0].updated,
                    f.names_added,
                    f.vendor_changed
                ),
                (0, 0, 0, 0),
                "{f:?}"
            );
        }
        std::fs::remove_dir_all(&dir).ok();
    }

    /// `run_all`, as the app's Sync box and `midas sync` call it: it finds the files under the game folder,
    /// needs two accounts, gives one verdict per link, and opens (creates) the archive for the links.
    #[test]
    fn run_all_finds_the_accounts() {
        let dir = std::env::temp_dir().join(format!("midas-runall-test-{}", std::process::id()));
        let wow = dir.join("game");
        let db = dir.join("midas.sqlite");
        let file = |acct: &str| {
            wow.join("WTF")
                .join("Account")
                .join(acct)
                .join("SavedVariables")
                .join("Midas.lua")
        };
        let text = |m: i64| {
            format!("MidasDB = {{ prices = {{ [\"6933|1|Alliance\"] = {{ [10] = {{ m = {m}, q = 5, t = 100, h = {{ {m} }}, ht = {{ 100 }} }} }} }} }}")
        };
        std::fs::create_dir_all(file("A#1").parent().unwrap()).unwrap();
        std::fs::write(file("A#1"), text(100)).unwrap();
        let err = run_all(&wow, &db, 1000, false).unwrap_err();
        assert!(err.contains("found 1 Midas.lua"), "{err}");

        std::fs::create_dir_all(file("A#2").parent().unwrap()).unwrap();
        std::fs::write(file("A#2"), text(90)).unwrap();
        let run = run_all(&wow, &db, 1000, false).unwrap();
        assert!(!run.report.written);
        assert_eq!(run.report.files.len(), 2);
        assert_eq!(run.verdicts.len(), run.report.links.len());
        assert!(run.warning.is_none(), "{:?}", run.warning);
        assert!(db.exists(), "the archive is opened for the links");
        assert_eq!(
            std::fs::read_to_string(file("A#1")).unwrap(),
            text(100),
            "a dry run writes nothing"
        );
        std::fs::remove_dir_all(&dir).ok();
    }

    #[test]
    fn verdicts_in_words() {
        let link = |compared, same, remembered| Link {
            a: "a".into(),
            b: "b".into(),
            compared,
            identical: 0,
            same,
            remembered,
        };
        assert!(link(10, true, true).verdict().contains("earlier sync"));
        assert_eq!(link(200, true, false).verdict(), "one auction house");
        assert!(link(10, false, false).verdict().contains("too few items"));
        assert_eq!(link(200, false, false).verdict(), "kept apart");
    }

    #[test]
    fn remembered_links_hold_when_scans_are_far_apart() {
        let (a, b) = tables(200, 200, 1000, 1000 + 5 * 3600);
        let all = BTreeMap::from([
            ("6923|1|Alliance".to_string(), a),
            ("6933|1|Alliance".to_string(), b),
        ]);
        let (groups, links) = group_keys(&all, &[]);
        assert_eq!(groups["6923|1|Alliance"].len(), 1, "no evidence today");
        assert!(!links[0].same);
        let known = vec![("6933|1|Alliance".to_string(), "6923|1|Alliance".to_string())];
        let (groups, links) = group_keys(&all, &known);
        assert_eq!(
            groups["6923|1|Alliance"].len(),
            2,
            "linked by an earlier sync, either order"
        );
        assert!(links[0].same && links[0].remembered);

        let con = rusqlite::Connection::open_in_memory().unwrap();
        crate::archive::create_schema(&con).unwrap();
        let (a, b) = tables(200, 200, 1000, 2000);
        let all = BTreeMap::from([
            ("6923|1|Alliance".to_string(), a),
            ("6933|1|Alliance".to_string(), b),
        ]);
        let (_, links) = group_keys(&all, &[]);
        assert_eq!(remember_links(&con, &links, 5).unwrap(), 1);
        assert_eq!(
            known_links(&con).unwrap(),
            vec![("6923|1|Alliance".into(), "6933|1|Alliance".into())]
        );
    }

    /// `sync(.., write = true)` without the running-game check.
    fn sync_write_for_test(files: &[PathBuf], now: i64) -> SyncReport {
        WRITE_WITHOUT_GAME_CHECK.with(|f| f.set(true));
        let r = sync(files, now, true, &[]).unwrap();
        WRITE_WITHOUT_GAME_CHECK.with(|f| f.set(false));
        r
    }
}

// Tests write files while the developer's game may be open; a thread-local switch skips the check there.
thread_local! {
    static WRITE_WITHOUT_GAME_CHECK: std::cell::Cell<bool> = const { std::cell::Cell::new(false) };
}
