//! The ledger: what each character bought, posted, cancelled and sold (written by `Midas/Ledger.lua`).
//!
//! The addon keeps the newest 5000 entries per character, so the desktop app archives every entry in
//! `midas.sqlite` (table `ledger`) and reads them back from there: the history outlives the addon's cap.
//! There is no Python version; the tests here are the reference.
//!
//! The page shows money in and out, not profit on goods: what you paid for items you still hold isn't
//! subtracted from anything until they sell.

use std::collections::HashMap;

use rusqlite::{params, Connection};
use serde::Serialize;

use crate::saved::{ItemId, LedgerEntry, MidasDb};

/// The text that identifies one entry, so the same entry read from `Midas.lua` again (on every load) is
/// stored once. Two real entries never share all of these: they'd be the same event.
pub fn key(guid: &str, e: &LedgerEntry) -> String {
    // `{:?}` prints an `Option` as `Some(5)` / `None`, which is fine for a key nobody reads.
    format!(
        "{guid}|{}|{}|{:?}|{:?}|{:?}|{:?}",
        e.t, e.kind, e.id, e.name, e.qty, e.total
    )
}

/// Add the ledger entries in one account's `MidasDB` that the archive doesn't have yet. Returns how many.
pub fn archive(con: &mut Connection, db: &MidasDb) -> rusqlite::Result<usize> {
    let tx = con.transaction()?;
    let mut added = 0;
    {
        // The statement borrows `tx`, so it lives in this inner block and is dropped before `commit`,
        // which needs `tx` back whole.
        let mut insert = tx.prepare(
            "INSERT OR IGNORE INTO ledger(key, guid, t, kind, item_id, name, qty, unit, total, deposit, cut,
                                          net, duration, ah, unsure)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15)",
        )?;
        for (guid, entries) in &db.ledger {
            for e in entries {
                // `execute` returns how many rows changed: 0 when `OR IGNORE` skipped a known key.
                added += insert.execute(params![
                    key(guid, e),
                    guid,
                    e.t,
                    e.kind,
                    e.id,
                    e.name,
                    e.qty,
                    sql(e.unit),
                    sql(e.total),
                    sql(e.deposit),
                    sql(e.cut),
                    sql(e.net),
                    e.duration,
                    e.ah,
                    e.unsure
                ])?;
            }
        }
    }
    tx.commit()?;
    Ok(added)
}

/// Copper as SQLite stores it. SQLite's integers are signed 64-bit (`i64`), so rusqlite won't store a `u64`
/// (it could be too big). No amount of copper comes near `i64::MAX`, so `as` is safe here; `as` converts
/// between number types without checking, which is why it's kept to these two small functions.
fn sql(v: Option<u64>) -> Option<i64> {
    v.map(|v| v as i64)
}

fn copper(v: Option<i64>) -> Option<u64> {
    v.map(|v| v.max(0) as u64)
}

/// Every archived entry, per character, oldest first.
pub fn load(con: &Connection) -> rusqlite::Result<HashMap<String, Vec<LedgerEntry>>> {
    // An archive opened read-only may be older than the ledger table: then nothing is archived yet.
    let has_table: bool = con.query_row(
        "SELECT EXISTS(SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = 'ledger')",
        [],
        |r| r.get(0),
    )?;
    if !has_table {
        return Ok(HashMap::new());
    }
    let mut stmt = con.prepare(
        "SELECT guid, t, kind, item_id, name, qty, unit, total, deposit, cut, net, duration, ah, unsure
         FROM ledger ORDER BY t, rowid",
    )?;
    let rows = stmt.query_map([], |r| {
        Ok((
            r.get::<_, String>(0)?,
            LedgerEntry {
                t: r.get(1)?,
                kind: r.get(2)?,
                id: r.get(3)?,
                name: r.get(4)?,
                qty: r.get(5)?,
                unit: copper(r.get(6)?),
                total: copper(r.get(7)?),
                deposit: copper(r.get(8)?),
                cut: copper(r.get(9)?),
                net: copper(r.get(10)?),
                duration: r.get(11)?,
                ah: r.get(12)?,
                // SQLite has no true/false; NULL from an old row counts as false.
                unsure: r.get::<_, Option<bool>>(13)?.unwrap_or(false),
            },
        ))
    })?;
    let mut out: HashMap<String, Vec<LedgerEntry>> = HashMap::new();
    for row in rows {
        let (guid, e) = row?;
        out.entry(guid).or_default().push(e);
    }
    Ok(out)
}

/// Put archived entries and the files' entries together: each entry once, oldest first.
pub fn combine(
    into: &mut HashMap<String, Vec<LedgerEntry>>,
    archived: HashMap<String, Vec<LedgerEntry>>,
) {
    for (guid, old) in archived {
        let list = into.entry(guid.clone()).or_default();
        let mut seen: std::collections::HashSet<String> =
            list.iter().map(|e| key(&guid, e)).collect();
        for e in old {
            // `insert` returns false when the key was already there: then the entry is a duplicate.
            if seen.insert(key(&guid, &e)) {
                list.push(e);
            }
        }
        list.sort_by_key(|e| e.t);
    }
}

// ------------------------------------------------------------------------------------------------
// What the items you hold cost you
// ------------------------------------------------------------------------------------------------

/// What the units of an item a character holds cost, on average, and how many of them that covers.
#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub struct Paid {
    /// Copper per item.
    pub each: f64,
    /// Units held that a recorded buy accounts for. Can be fewer than the stock: farmed items, or ones
    /// bought before the ledger existed or in Blizzard's own AH window, have no recorded price.
    pub units: u32,
}

/// The average paid for the items in `stock` (`entries` oldest first, as the addon and the archive keep
/// them). The units held are taken to be the most recent buys: older ones are used up first. So the newest
/// buys are matched against the stock until it is covered.
pub fn paid_for_stock(
    entries: &[LedgerEntry],
    stock: &HashMap<ItemId, u32>,
) -> HashMap<ItemId, Paid> {
    // Item -> (units matched so far, what they cost).
    let mut matched: HashMap<ItemId, (u32, f64)> = HashMap::new();
    // `.rev()` walks the entries backwards: newest first.
    for e in entries.iter().rev() {
        let (Some(id), Some(qty), Some(total)) = (e.id, e.qty, e.total) else {
            continue;
        };
        let held = stock.get(&id).copied().unwrap_or(0);
        if e.kind != "buy" || qty == 0 || held == 0 {
            continue;
        }
        let m = matched.entry(id).or_insert((0, 0.0));
        let take = qty.min(held - m.0); // `held - m.0` can't go below zero: m.0 never passes `held`
        m.0 += take;
        m.1 += total as f64 / f64::from(qty) * f64::from(take);
    }
    matched
        .into_iter()
        .filter(|(_, (units, _))| *units > 0)
        .map(|(id, (units, cost))| {
            (
                id,
                Paid {
                    each: cost / f64::from(units),
                    units,
                },
            )
        })
        .collect()
}

// ------------------------------------------------------------------------------------------------
// What the page gets
// ------------------------------------------------------------------------------------------------

/// Money in and out for a set of entries (copper).
#[derive(Debug, Default, Clone, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Flow {
    pub bought: u64,
    /// What buying cost.
    pub spent: u64,
    pub posted: u64,
    /// Deposits paid when posting (a sale's mail pays its deposit back, counted in `received`).
    pub deposits: u64,
    pub sold: u64,
    /// Sales before the AH cut.
    pub sales: u64,
    pub cut: u64,
    /// What sale mails paid.
    pub received: u64,
    /// `received - spent - deposits`: negative while you're still buying more than you sell. `i64`, since
    /// it can go below zero.
    pub net: i64,
}

impl Flow {
    fn add(&mut self, e: &LedgerEntry) {
        let q = u64::from(e.qty.unwrap_or(1));
        match e.kind.as_str() {
            "buy" => {
                self.bought += q;
                self.spent += e.total.unwrap_or(0);
            }
            "post" => {
                self.posted += q;
                self.deposits += e.deposit.unwrap_or(0);
            }
            "sale" => {
                self.sold += q;
                self.sales += e.total.unwrap_or(0);
                self.cut += e.cut.unwrap_or(0);
                // An older entry without `net` would have paid the amount minus the cut plus the deposit.
                self.received += e.net.unwrap_or_else(|| {
                    (e.total.unwrap_or(0) + e.deposit.unwrap_or(0))
                        .saturating_sub(e.cut.unwrap_or(0))
                });
            }
            _ => {} // cancels move no money (the lost deposit was already counted when posting)
        }
        self.net = self.received as i64 - self.spent as i64 - self.deposits as i64;
    }
}

/// One entry for the page, with the character's name.
#[derive(Debug, Serialize)]
pub struct EntryView {
    #[serde(rename = "char")]
    pub character: String,
    #[serde(flatten)]
    pub entry: EntryFields,
}

/// The entry's own fields, renamed for JSON. (`LedgerEntry` keeps the addon's short names for reading.)
#[derive(Debug, Serialize)]
pub struct EntryFields {
    pub t: i64,
    pub kind: String,
    pub id: Option<ItemId>,
    pub name: Option<String>,
    pub qty: Option<u32>,
    pub unit: Option<u64>,
    pub total: Option<u64>,
    pub deposit: Option<u64>,
    pub cut: Option<u64>,
    pub net: Option<u64>,
    pub ah: Option<String>,
    pub unsure: bool,
}

#[derive(Debug, Serialize)]
pub struct ItemFlow {
    pub id: Option<ItemId>,
    pub name: Option<String>,
    #[serde(flatten)]
    pub flow: Flow,
}

#[derive(Debug, Serialize)]
pub struct LedgerView {
    /// Newest first.
    pub entries: Vec<EntryView>,
    /// Per item, most money received first.
    pub items: Vec<ItemFlow>,
    pub totals: Flow,
}

/// Build the page's data. `names` fills in item names the entries don't carry; `char_names` maps a GUID to
/// the character's name.
pub fn view(
    ledger: &HashMap<String, Vec<LedgerEntry>>,
    names: &HashMap<ItemId, String>,
    char_names: &HashMap<String, String>,
) -> LedgerView {
    let mut totals = Flow::default();
    // Per item: keyed by the ID, or by the name for items without one.
    let mut items: HashMap<(Option<ItemId>, Option<String>), Flow> = HashMap::new();
    let mut entries = Vec::new();
    for (guid, list) in ledger {
        let who = char_names
            .get(guid)
            .cloned()
            .unwrap_or_else(|| guid.clone());
        for e in list {
            let name = e
                .name
                .clone()
                .or_else(|| e.id.and_then(|id| names.get(&id).cloned()));
            totals.add(e);
            let item_key = if e.id.is_some() {
                (e.id, None)
            } else {
                (None, name.clone())
            };
            items.entry(item_key).or_default().add(e);
            entries.push(EntryView {
                character: who.clone(),
                entry: EntryFields {
                    t: e.t,
                    kind: e.kind.clone(),
                    id: e.id,
                    name,
                    qty: e.qty,
                    unit: e.unit,
                    total: e.total,
                    deposit: e.deposit,
                    cut: e.cut,
                    net: e.net,
                    ah: e.ah.clone(),
                    unsure: e.unsure,
                },
            });
        }
    }
    entries.sort_by(|a, b| {
        b.entry
            .t
            .cmp(&a.entry.t)
            .then_with(|| a.character.cmp(&b.character))
    });
    let mut items: Vec<ItemFlow> = items
        .into_iter()
        .map(|((id, name), flow)| ItemFlow {
            id,
            name: name.or_else(|| id.and_then(|id| names.get(&id).cloned())),
            flow,
        })
        .collect();
    items.sort_by(|a, b| {
        b.flow
            .received
            .cmp(&a.flow.received)
            .then_with(|| b.flow.spent.cmp(&a.flow.spent))
            .then_with(|| a.name.cmp(&b.name))
    });
    LedgerView {
        entries,
        items,
        totals,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::archive;

    fn e(t: i64, kind: &str, id: Option<ItemId>, qty: u32, total: u64) -> LedgerEntry {
        LedgerEntry {
            t,
            kind: kind.into(),
            id,
            qty: Some(qty),
            total: Some(total),
            ..LedgerEntry::default()
        }
    }

    fn sample() -> MidasDb {
        let mut db = MidasDb::default();
        let sale = LedgerEntry {
            cut: Some(50),
            deposit: Some(10),
            net: Some(960),
            name: Some("Peacebloom".into()),
            ..e(300, "sale", Some(10), 10, 1000)
        };
        let post = LedgerEntry {
            deposit: Some(10),
            unit: Some(100),
            ..e(200, "post", Some(10), 10, 1000)
        };
        let nameless = LedgerEntry {
            name: Some("Mystery".into()),
            cut: Some(5),
            net: Some(95),
            ..e(400, "sale", None, 1, 100)
        };
        db.ledger.insert(
            "G1".into(),
            vec![
                e(100, "buy", Some(10), 20, 1200),
                post,
                sale,
                nameless,
                e(500, "cancel", Some(10), 1, 0),
            ],
        );
        db
    }

    fn memory_db() -> Connection {
        let con = Connection::open_in_memory().unwrap();
        archive::create_schema(&con).unwrap();
        con
    }

    #[test]
    fn archive_adds_each_entry_once() {
        let mut con = memory_db();
        let db = sample();
        assert_eq!(archive(&mut con, &db).unwrap(), 5);
        assert_eq!(
            archive(&mut con, &db).unwrap(),
            0,
            "loading the same file again adds nothing"
        );
        let back = load(&con).unwrap();
        assert_eq!(
            back["G1"], db.ledger["G1"],
            "every field comes back as it went in"
        );
    }

    #[test]
    fn an_archive_without_the_table_has_no_entries() {
        let con = Connection::open_in_memory().unwrap(); // no schema at all, like an old midas.sqlite
        assert!(load(&con).unwrap().is_empty());
    }

    #[test]
    fn combine_keeps_archived_entries_the_file_dropped() {
        let mut con = memory_db();
        archive(&mut con, &sample()).unwrap();
        // The addon's cap dropped the two oldest; the file now has one new entry.
        let mut file = sample().ledger;
        let list = file.get_mut("G1").unwrap();
        list.drain(0..2);
        list.push(e(600, "buy", Some(11), 1, 30));
        combine(&mut file, load(&con).unwrap());
        let times: Vec<i64> = file["G1"].iter().map(|e| e.t).collect();
        assert_eq!(
            times,
            vec![100, 200, 300, 400, 500, 600],
            "each entry once, oldest first"
        );
    }

    #[test]
    fn money_in_and_out() {
        let names = HashMap::from([(10, "Peacebloom".to_string())]);
        let chars = HashMap::from([("G1".to_string(), "Fookie".to_string())]);
        let v = view(&sample().ledger, &names, &chars);
        let t = &v.totals;
        assert_eq!((t.bought, t.spent), (20, 1200));
        assert_eq!((t.posted, t.deposits), (10, 10));
        assert_eq!((t.sold, t.sales, t.cut, t.received), (11, 1100, 55, 1055));
        assert_eq!(
            t.net,
            1055 - 1200 - 10,
            "received - spent - deposits, below zero here"
        );
        assert_eq!(v.entries[0].entry.kind, "cancel", "newest first");
        assert_eq!(v.entries[0].character, "Fookie");
        assert_eq!(
            v.entries[4].entry.name.as_deref(),
            Some("Peacebloom"),
            "names filled in from the cache"
        );
    }

    #[test]
    fn per_item_by_id_or_by_name() {
        let v = view(&sample().ledger, &HashMap::new(), &HashMap::new());
        assert_eq!(v.items.len(), 2);
        let pb = v.items.iter().find(|i| i.id == Some(10)).unwrap();
        assert_eq!(
            (pb.flow.spent, pb.flow.received, pb.flow.net),
            (1200, 960, 960 - 1200 - 10)
        );
        let mystery = v.items.iter().find(|i| i.id.is_none()).unwrap();
        assert_eq!(
            (mystery.name.as_deref(), mystery.flow.received),
            (Some("Mystery"), 95)
        );
        assert_eq!(
            v.entries[0].character, "G1",
            "an unknown character shows its GUID"
        );
    }

    #[test]
    fn a_sale_without_net_is_worked_out() {
        let mut f = Flow::default();
        f.add(&LedgerEntry {
            cut: Some(50),
            deposit: Some(10),
            ..e(1, "sale", Some(1), 1, 1000)
        });
        assert_eq!(f.received, 960);
    }

    #[test]
    fn paid_for_what_is_held() {
        let buys = vec![
            e(100, "buy", Some(10), 10, 1000), // 10 at 100 each, oldest
            e(200, "sale", Some(10), 5, 5000), // sales don't count
            e(300, "buy", Some(10), 4, 800),   // 4 at 200 each
            e(400, "buy", Some(10), 2, 600),   // 2 at 300 each, newest
            e(500, "buy", Some(11), 3, 30),    // not held at all
        ];
        // 5 held: the newest 2 (300) + the 3 before them (200) = 1200 / 5 = 240
        let paid = paid_for_stock(&buys, &HashMap::from([(10, 5)]));
        assert_eq!(
            paid[&10],
            Paid {
                each: 240.0,
                units: 5
            }
        );
        assert!(!paid.contains_key(&11), "only items held");
        // 20 held, 16 bought: all 16 are matched, the other 4 have no recorded price
        let paid = paid_for_stock(&buys, &HashMap::from([(10, 20)]));
        assert_eq!(
            paid[&10],
            Paid {
                each: (1000.0 + 800.0 + 600.0) / 16.0,
                units: 16
            }
        );
        assert!(
            paid_for_stock(&buys, &HashMap::new()).is_empty(),
            "nothing held"
        );
    }
}
