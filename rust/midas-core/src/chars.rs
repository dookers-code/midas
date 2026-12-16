//! The character pages: every character's gold and items, priced with Midas's AH data, and "where is my
//! item?" across characters. Built from `MidasDB.chars` (written by `Midas/Chars.lua`); there is no Python
//! version of this page, so these tests are the reference.
//!
//! Prices: an item is worth its market value on the AH that character uses (same server and faction),
//! falling back to the current lowest listing; items with no price count as 0 and are counted as unpriced.

use std::collections::HashMap;

use serde::Serialize;

use crate::data::Data;
use crate::prices::ah_label;
use crate::saved::{CharRec, GoldSample, ItemId, Profession};

/// The places a character keeps things, in the order the page shows them.
pub const PLACES: [&str; 4] = ["bags", "bank", "mail", "auctions"];

/// The overview page.
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CharsView {
    pub chars: Vec<CharCard>,
    /// Sums over every character (copper).
    pub total_gold: u64,
    pub total_items: u64,
    pub total_on_ah: u64,
}

/// One character's card. Money is in copper.
#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CharCard {
    pub guid: String,
    pub name: String,
    pub account: String,
    pub server: Option<String>,
    pub class: Option<String>,
    pub faction: Option<String>,
    pub level: Option<u32>,
    pub gold: u64,
    pub mail_gold: u64,
    /// What the items in bags, bank and mail are worth.
    pub items_value: u64,
    /// How many different items there had no price.
    pub unpriced: usize,
    /// What the active auctions would bring if they all sold (before the AH cut).
    pub on_ah: u64,
    pub auctions: usize,
    pub sold: usize,
    /// The AH used for prices, if one matched.
    pub ah: Option<String>,
    pub profs: Vec<Profession>,
    pub seen: HashMap<String, i64>,
    pub updated: i64,
    /// Gold history, oldest first: `[{"t": time, "m": copper}]`.
    pub history: Vec<GoldPoint>,
}

#[derive(Debug, Serialize, PartialEq)]
pub struct GoldPoint {
    pub t: i64,
    pub m: u64,
}

// `impl From<&A> for B` once, and `.map(B::from)` works everywhere after.
impl From<&GoldSample> for GoldPoint {
    fn from(s: &GoldSample) -> Self {
        GoldPoint {
            t: s.time,
            m: s.money,
        }
    }
}

/// One answer to "where is it?": an item, and how many each character has in each place.
#[derive(Debug, Serialize)]
pub struct WhereRow {
    pub id: ItemId,
    pub name: Option<String>,
    /// Unit price used (copper), if known.
    pub price: Option<f64>,
    pub total: u64,
    pub value: u64,
    pub places: Vec<WherePlace>,
}

#[derive(Debug, Serialize)]
pub struct WherePlace {
    pub char: String,
    pub place: &'static str,
    pub count: u64,
}

/// The AH a character trades on: the price table whose key starts with its server and ends with its faction
/// (`"6933|1|Alliance"`). The active AH wins if it fits; otherwise the first match by key, so it's stable.
pub fn ah_for<'a>(data: &'a Data, rec: &CharRec) -> Option<&'a str> {
    let server = rec.server.as_deref()?; // `?` on an Option: no server -> return None right here
    let faction = rec.faction.as_deref().unwrap_or("");
    let prefix = format!("{server}|");
    let fits = |key: &str| key.starts_with(&prefix) && ah_label(key) == faction;
    if let Some(active) = data.db.active_ah.as_deref().filter(|k| fits(k)) {
        return data
            .db
            .prices
            .get_key_value(active)
            .map(|(k, _)| k.as_str());
    }
    let mut keys: Vec<&str> = data
        .db
        .prices
        .keys()
        .map(String::as_str)
        .filter(|k| fits(k))
        .collect();
    keys.sort();
    keys.first().copied()
}

/// Unit price of each item on one AH: market value, or the lowest listing when there's no history.
pub fn price_table(data: &Data, key: Option<&str>) -> HashMap<ItemId, f64> {
    let Some(key) = key else {
        return HashMap::new();
    };
    data.rows(key)
        .iter()
        .filter_map(|r| {
            let p = if r.mv > 0.0 { r.mv } else { r.min };
            (p > 0.0).then_some((r.id, p)) // `bool::then_some`: Some(value) if true, None if false
        })
        .collect() // an iterator of (key, value) pairs collects straight into a HashMap
}

/// Value of a set of item counts, and how many of the items had no price.
fn value_of(items: &HashMap<ItemId, u32>, prices: &HashMap<ItemId, f64>) -> (u64, usize) {
    let mut value = 0.0;
    let mut unpriced = 0;
    for (id, &count) in items {
        match prices.get(id) {
            Some(p) => value += p * f64::from(count),
            None => unpriced += 1,
        }
    }
    (value.round() as u64, unpriced)
}

/// Every character, richest first (gold plus items plus auctions).
pub fn overview(data: &Data) -> CharsView {
    let mut chars: Vec<CharCard> = data
        .db
        .chars
        .iter()
        .map(|(guid, rec)| card(data, guid, rec))
        .collect();
    let worth = |c: &CharCard| c.gold + c.mail_gold + c.items_value + c.on_ah;
    // `cmp` on the other way round (b before a) sorts largest first; ties by name keep it stable.
    chars.sort_by(|a, b| worth(b).cmp(&worth(a)).then_with(|| a.name.cmp(&b.name)));
    CharsView {
        total_gold: chars.iter().map(|c| c.gold + c.mail_gold).sum(),
        total_items: chars.iter().map(|c| c.items_value).sum(),
        total_on_ah: chars.iter().map(|c| c.on_ah).sum(),
        chars,
    }
}

fn card(data: &Data, guid: &str, rec: &CharRec) -> CharCard {
    let ah = ah_for(data, rec);
    let prices = price_table(data, ah);
    // Bags, bank and mail added up into one map before pricing.
    let mut held: HashMap<ItemId, u32> = HashMap::new();
    for place in [&rec.bags, &rec.bank, &rec.mail] {
        for (&id, &n) in place {
            *held.entry(id).or_default() += n; // `*` writes through the reference `entry` gives back
        }
    }
    let (items_value, unpriced) = value_of(&held, &prices);
    let active = rec.auctions.iter().filter(|a| !a.sold);
    CharCard {
        guid: guid.to_string(),
        name: rec.name.clone(),
        account: rec.account.clone(),
        server: rec.server.clone(),
        class: rec.class.clone(),
        faction: rec.faction.clone(),
        level: rec.level,
        gold: rec.money,
        mail_gold: rec.mail_gold,
        items_value,
        unpriced,
        // Active auctions: `p` is per item, so price x quantity. (Sold ones are already gold in the mail.)
        on_ah: active.clone().map(|a| a.price * u64::from(a.qty)).sum(),
        auctions: active.count(),
        sold: rec.auctions.iter().filter(|a| a.sold).count(),
        ah: ah.map(str::to_string),
        profs: rec.profs.clone(),
        seen: rec.seen.clone(),
        updated: rec.updated,
        history: rec.gold.iter().map(GoldPoint::from).collect(),
    }
}

/// "Where is it?": items whose name contains `query` (any case), or whose ID is `query`, with every
/// character and place holding some. Most valuable first; at most `limit` items. An empty query lists
/// everything, which makes it the "most valuable holdings" list too.
pub fn where_is(data: &Data, query: &str, limit: usize) -> Vec<WhereRow> {
    let q = query.trim().to_lowercase();
    let mut rows: HashMap<ItemId, WhereRow> = HashMap::new();
    for rec in data.db.chars.values() {
        let prices = price_table(data, ah_for(data, rec));
        let active: Vec<(ItemId, u32)> = rec
            .auctions
            .iter()
            .filter(|a| !a.sold)
            .map(|a| (a.id, a.qty))
            .collect();
        // Each place as a list of (item, count), so the four can be handled by one loop.
        let places: [(&'static str, Vec<(ItemId, u32)>); 4] = [
            ("bags", rec.bags.iter().map(|(&i, &n)| (i, n)).collect()),
            ("bank", rec.bank.iter().map(|(&i, &n)| (i, n)).collect()),
            ("mail", rec.mail.iter().map(|(&i, &n)| (i, n)).collect()),
            ("auctions", active),
        ];
        for (place, items) in places {
            for (id, n) in items {
                let name = data.db.names.get(&id);
                let matches = q.is_empty()
                    || id.to_string() == q
                    || name.is_some_and(|s| s.to_lowercase().contains(&q));
                if !matches || n == 0 {
                    continue;
                }
                let row = rows.entry(id).or_insert_with(|| WhereRow {
                    id,
                    name: name.cloned(),
                    price: None,
                    total: 0,
                    value: 0,
                    places: Vec::new(),
                });
                let price = prices.get(&id).copied();
                row.price = row.price.or(price);
                row.total += u64::from(n);
                row.value += price.map_or(0, |p| (p * f64::from(n)).round() as u64);
                row.places.push(WherePlace {
                    char: rec.name.clone(),
                    place,
                    count: u64::from(n),
                });
            }
        }
    }
    let mut out: Vec<WhereRow> = rows.into_values().collect();
    for row in &mut out {
        // Places in page order, then by character name.
        row.places.sort_by_key(|p| {
            let i = PLACES.iter().position(|&x| x == p.place).unwrap_or(9);
            (i, p.char.clone())
        });
    }
    out.sort_by(|a, b| {
        b.value
            .cmp(&a.value)
            .then_with(|| a.name.cmp(&b.name))
            .then_with(|| a.id.cmp(&b.id))
    });
    out.truncate(limit);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::data::History;
    use crate::saved::{MidasDb, OwnedAuction, PriceRec};

    fn rec(min: f64, history: Vec<f64>) -> PriceRec {
        PriceRec {
            min,
            qty: 10.0,
            seen: 100,
            history,
            ..PriceRec::default()
        }
    }

    /// Two characters on two accounts and servers, one AH each, plus a Horde AH on the first server.
    fn sample() -> Data {
        let mut db = MidasDb::default();
        db.names.insert(10, "Peacebloom".into());
        db.names.insert(11, "Silverleaf".into());
        db.names.insert(12, "Mystery Item".into());
        // Peacebloom: market value 100 (history); Silverleaf: no history, lowest 30.
        db.prices.insert(
            "6933|1|Alliance".into(),
            HashMap::from([(10, rec(90.0, vec![100.0; 5])), (11, rec(30.0, vec![]))]),
        );
        db.prices.insert(
            "6933|1|Horde".into(),
            HashMap::from([(10, rec(5000.0, vec![5000.0; 5]))]),
        );
        db.prices.insert(
            "6923|1|Alliance".into(),
            HashMap::from([(10, rec(50.0, vec![50.0; 5]))]),
        );
        let fookie = CharRec {
            name: "Fookie".into(),
            server: Some("6933".into()),
            faction: Some("Alliance".into()),
            money: 1000,
            mail_gold: 5,
            bags: HashMap::from([(10, 20), (12, 1)]),
            bank: HashMap::from([(10, 5), (11, 2)]),
            mail: HashMap::from([(11, 1)]),
            auctions: vec![
                OwnedAuction {
                    id: 10,
                    qty: 4,
                    price: 95,
                    sold: false,
                },
                OwnedAuction {
                    id: 11,
                    qty: 1,
                    price: 999,
                    sold: true,
                },
            ],
            gold: vec![
                GoldSample { time: 1, money: 0 },
                GoldSample {
                    time: 2,
                    money: 1000,
                },
            ],
            account: "A#2".into(),
            updated: 2,
            ..CharRec::default()
        };
        let wooker = CharRec {
            name: "Wooker".into(),
            server: Some("6923".into()),
            faction: Some("Alliance".into()),
            money: 0,
            bags: HashMap::from([(10, 2)]),
            account: "A#4".into(),
            ..CharRec::default()
        };
        db.chars.insert("Player-6933-1".into(), fookie);
        db.chars.insert("Player-6923-2".into(), wooker);
        Data::new(db, History::default(), 200)
    }

    #[test]
    fn each_character_uses_its_own_server_and_faction() {
        let data = sample();
        let fookie = &data.db.chars["Player-6933-1"];
        assert_eq!(ah_for(&data, fookie), Some("6933|1|Alliance"));
        let wooker = &data.db.chars["Player-6923-2"];
        assert_eq!(ah_for(&data, wooker), Some("6923|1|Alliance"));
        let nowhere = CharRec {
            server: Some("1".into()),
            ..CharRec::default()
        };
        assert_eq!(ah_for(&data, &nowhere), None);
    }

    #[test]
    fn market_value_first_then_lowest() {
        let data = sample();
        let p = price_table(&data, Some("6933|1|Alliance"));
        assert_eq!(p[&10], 100.0, "market value");
        assert_eq!(p[&11], 30.0, "no history: the lowest listing");
        assert!(price_table(&data, None).is_empty());
    }

    #[test]
    fn a_card_adds_up_gold_items_and_auctions() {
        let v = overview(&sample());
        let f = &v.chars[0];
        assert_eq!(f.name, "Fookie", "richest first");
        assert_eq!((f.gold, f.mail_gold), (1000, 5));
        // bags+bank+mail: 25 Peacebloom x 100 + 3 Silverleaf x 30 = 2590; the Mystery Item has no price
        assert_eq!((f.items_value, f.unpriced), (2590, 1));
        assert_eq!(
            (f.on_ah, f.auctions, f.sold),
            (4 * 95, 1, 1),
            "sold auctions don't count as on the AH"
        );
        assert_eq!(f.account, "A#2");
        assert_eq!(
            f.history,
            vec![GoldPoint { t: 1, m: 0 }, GoldPoint { t: 2, m: 1000 }]
        );
        let w = &v.chars[1];
        assert_eq!(
            w.items_value, 100,
            "Wooker's server prices Peacebloom at 50"
        );
        assert_eq!(v.total_gold, 1005);
        assert_eq!(v.total_items, 2690);
        assert_eq!(v.total_on_ah, 380);
    }

    #[test]
    fn where_is_finds_an_item_everywhere() {
        let data = sample();
        let rows = where_is(&data, "peace", 50);
        assert_eq!(rows.len(), 1);
        let r = &rows[0];
        assert_eq!((r.id, r.total), (10, 20 + 5 + 4 + 2));
        let places: Vec<(&str, &str, u64)> = r
            .places
            .iter()
            .map(|p| (p.place, p.char.as_str(), p.count))
            .collect();
        assert_eq!(
            places,
            vec![
                ("bags", "Fookie", 20),
                ("bags", "Wooker", 2),
                ("bank", "Fookie", 5),
                ("auctions", "Fookie", 4)
            ]
        );
        // each character's own price: 29 x 100 on Fookie's AH + 2 x 50 on Wooker's
        assert_eq!(r.value, 2900 + 100);
    }

    #[test]
    fn where_is_by_id_and_everything_by_value() {
        let data = sample();
        assert_eq!(where_is(&data, "11", 50)[0].id, 11);
        let all = where_is(&data, "", 50);
        let ids: Vec<ItemId> = all.iter().map(|r| r.id).collect();
        assert_eq!(ids, vec![10, 11, 12], "most valuable first, unpriced last");
        assert_eq!(where_is(&data, "", 1).len(), 1, "limit");
        assert!(where_is(&data, "nothing like this", 50).is_empty());
    }
}
