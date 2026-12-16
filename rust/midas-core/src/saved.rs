//! Loading `SavedVariables/Midas.lua`, the file the game writes on `/reload` or logout.
//!
//! The file is Lua source (`MidasDB = { ... }`), so instead of writing a parser we run it in a real
//! Lua interpreter (the `mlua` crate) and then convert the resulting `MidasDB` table into typed Rust
//! structs with `serde`. This is the Rust version of `load_saved` and `saved_files` in
//! `tools/ingest.py`. The field layout is documented in `docs/ARCHITECTURE.md` ("Saved data").
//!
//! Only the parts the portal uses are loaded. Serde skips every other key in the file
//! (`lastCtx`, `probe`, `ahFrame`, ...), so new addon fields never break loading.

use std::collections::HashMap;
use std::fmt;
use std::path::{Path, PathBuf};

use mlua::{Lua, LuaOptions, LuaSerdeExt, StdLib, Value};
use serde::{Deserialize, Serialize};

/// Where the game lives if `WOW_DIR` isn't set.
pub const DEFAULT_WOW_DIR: &str = r"D:\Blizzard Games\World of Warcraft\_forever_";

/// An item ID as the game uses it (`u32`: an unsigned 32-bit integer, so it can't be negative).
pub type ItemId = u32;

// ------------------------------------------------------------------------------------------------
// The data shapes
//
// `#[derive(Deserialize)]` makes serde write the code that fills each struct from the Lua table.
// It matches Lua keys to field names. Where they differ, `#[serde(rename = "...")]` gives the Lua
// name. `#[serde(default)]` means "if the key is missing, use the empty/zero value", so an old or
// half-written file still loads.
// ------------------------------------------------------------------------------------------------

/// The whole `MidasDB` table (the parts we use).
#[derive(Debug, Default, Deserialize)]
#[serde(default)]
pub struct MidasDb {
    /// Item-name cache: item ID -> name.
    pub names: HashMap<ItemId, String>,
    /// Price database: AH key (like `"6933|1|Alliance"`) -> item ID -> record.
    pub prices: HashMap<String, HashMap<ItemId, PriceRec>>,
    /// Latest live listings per AH and item.
    pub listings: HashMap<String, HashMap<ItemId, Listing>>,
    pub groups: Vec<Group>,
    /// Recent scan snapshots that `ingest` hasn't archived to SQLite yet.
    pub scans: Vec<Scan>,
    #[serde(rename = "lastScan")]
    pub last_scan: HashMap<String, LastScan>,
    pub log: Vec<String>,
    #[serde(rename = "postLog")]
    pub post_log: Vec<String>,
    #[serde(rename = "shopLog")]
    pub shop_log: Vec<String>,
    /// The AH key that was open last (`Option`: older files don't have it).
    #[serde(rename = "activeAH")]
    pub active_ah: Option<String>,
    /// The real server ID ("6933"). Older scans carried a layer ID in their AH key instead, and archiving
    /// replaces it with this. Kept as a raw JSON value because older files wrote it as a number.
    #[serde(rename = "serverID")]
    pub server_id: Option<serde_json::Value>,
    /// Character snapshots (`Midas/Chars.lua`): player GUID -> what that character owns.
    pub chars: HashMap<String, CharRec>,
    /// The ledger (`Midas/Ledger.lua`): player GUID -> buys, posts, cancels and sales, oldest first.
    pub ledger: HashMap<String, Vec<LedgerEntry>>,
    /// Recipes (`Midas/Crafts.lua`): player GUID -> professions and what each recipe needs and makes.
    pub recipes: HashMap<String, CharRecipes>,
    /// The crafting queue (`Midas/Queue.lua`): player GUID -> recipes to craft, in order.
    pub queue: HashMap<String, Vec<QueueEntry>>,
    /// What merchants sell for (`Midas/Vendor.lua`): item ID -> price.
    pub vendor: HashMap<ItemId, VendorPrice>,
}

#[derive(Debug, Default, Clone, Deserialize)]
#[serde(default)]
pub struct CharRecipes {
    pub name: Option<String>,
    /// Profession name ("Alchemy") -> its recipes.
    pub profs: HashMap<String, ProfRecipes>,
}

#[derive(Debug, Default, Clone, Deserialize)]
#[serde(default)]
pub struct ProfRecipes {
    /// When the profession window was last read.
    pub t: i64,
    pub skill: Option<u32>,
    pub max: Option<u32>,
    /// Recipe ID -> recipe.
    pub list: HashMap<u32, Recipe>,
}

#[derive(Debug, Default, Clone, PartialEq, Deserialize)]
#[serde(default)]
pub struct Recipe {
    #[serde(rename = "n")]
    pub name: Option<String>,
    /// The item it makes; `None` for recipes that make no item (enchants and the like).
    pub out: Option<ItemId>,
    /// How many one craft makes, at least and at most.
    pub qmin: Option<f64>,
    pub qmax: Option<f64>,
    pub learned: bool,
    /// Basic reagents only.
    #[serde(rename = "r")]
    pub reagents: Vec<Reagent>,
}

#[derive(Debug, Default, Clone, PartialEq, Deserialize)]
#[serde(default)]
pub struct Reagent {
    pub id: ItemId,
    pub q: u32,
}

#[derive(Debug, Default, Clone, PartialEq, Deserialize)]
#[serde(default)]
pub struct QueueEntry {
    /// The recipe ID.
    pub id: u32,
    pub prof: String,
    /// Crafts left.
    pub n: u32,
}

#[derive(Debug, Default, Clone, PartialEq, Deserialize)]
#[serde(default)]
pub struct VendorPrice {
    /// Copper per item: a float, since a merchant may sell 200 for 270c (1.35c each).
    #[serde(rename = "p")]
    pub price: f64,
    /// How many one purchase gives.
    #[serde(rename = "s")]
    pub stack: u32,
    #[serde(rename = "t")]
    pub time: i64,
}

/// One ledger entry. Money is in copper; most fields only exist for some kinds, hence all the `Option`s.
#[derive(Debug, Default, Clone, PartialEq, Deserialize)]
#[serde(default)]
pub struct LedgerEntry {
    /// When it happened (a sale: when its mail was sent).
    pub t: i64,
    /// `"buy"`, `"post"`, `"cancel"` or `"sale"`.
    #[serde(rename = "k")]
    pub kind: String,
    /// The item ID; a sale of an item Midas never saw has only a name.
    pub id: Option<ItemId>,
    #[serde(rename = "n")]
    pub name: Option<String>,
    #[serde(rename = "q")]
    pub qty: Option<u32>,
    /// Unit price.
    #[serde(rename = "u")]
    pub unit: Option<u64>,
    /// Total: what a buy cost, a post's value, a sale's amount before the AH cut.
    #[serde(rename = "tot")]
    pub total: Option<u64>,
    #[serde(rename = "dep")]
    pub deposit: Option<u64>,
    /// The AH's cut of a sale.
    pub cut: Option<u64>,
    /// What a sale's mail paid (amount - cut + deposit back).
    pub net: Option<u64>,
    /// A post's duration index (1/2/3).
    #[serde(rename = "dur")]
    pub duration: Option<u32>,
    pub ah: Option<String>,
    /// A single-item buy with no success event to confirm it.
    pub unsure: bool,
}

/// One character's snapshot. Each place (bags, bank, mail, auctions) is as it was the last time the
/// addon could see it; `seen` says when.
#[derive(Debug, Default, Clone, Deserialize)]
#[serde(default)]
pub struct CharRec {
    pub name: String,
    /// Server ID from the GUID ("6933").
    pub server: Option<String>,
    /// Class file name ("DRUID"), race file name ("NightElf"), "Alliance" / "Horde".
    pub class: Option<String>,
    pub race: Option<String>,
    pub faction: Option<String>,
    pub level: Option<u32>,
    /// Gold in copper. `u64`: an unsigned 64-bit integer, so it can't be negative and won't overflow.
    pub money: u64,
    /// Gold history, oldest first.
    pub gold: Vec<GoldSample>,
    /// Item ID -> how many, per place.
    pub bags: HashMap<ItemId, u32>,
    pub bank: HashMap<ItemId, u32>,
    pub mail: HashMap<ItemId, u32>,
    /// Gold waiting in the mailbox (copper).
    #[serde(rename = "mailGold")]
    pub mail_gold: u64,
    pub auctions: Vec<OwnedAuction>,
    pub profs: Vec<Profession>,
    /// When each place was last read: "bags", "bank", "mail", "auctions" -> Unix seconds.
    pub seen: HashMap<String, i64>,
    pub updated: i64,
    /// Which account folder the file came from ("302628405#2"). Not in the file: `skip` tells serde to
    /// leave it out when reading and fill it with the default (an empty string); the loader sets it.
    #[serde(skip)]
    pub account: String,
}

/// `{ t = time, m = copper }`.
#[derive(Debug, Default, Clone, Copy, PartialEq, Deserialize)]
#[serde(default)]
pub struct GoldSample {
    #[serde(rename = "t")]
    pub time: i64,
    #[serde(rename = "m")]
    pub money: u64,
}

/// One of your auctions: `{ id, q, p, sold }`. `p` is the game's `buyoutAmount` as given: per item while
/// a commodity auction is up, the whole sale once it has sold (seen in game, see docs/FEATURES.md).
#[derive(Debug, Default, Clone, PartialEq, Deserialize)]
#[serde(default)]
pub struct OwnedAuction {
    pub id: ItemId,
    #[serde(rename = "q")]
    pub qty: u32,
    #[serde(rename = "p")]
    pub price: u64,
    pub sold: bool,
}

#[derive(Debug, Default, Clone, PartialEq, Deserialize, Serialize)]
#[serde(default)]
pub struct Profession {
    pub name: String,
    pub rank: Option<u32>,
    pub max: Option<u32>,
}

impl MidasDb {
    /// The server ID as text, whether the file stored it as a string or a number.
    pub fn server_id(&self) -> Option<String> {
        match self.server_id.as_ref()? {
            serde_json::Value::String(s) if !s.is_empty() => Some(s.clone()),
            serde_json::Value::Number(n) => {
                Some(n.as_i64().map_or_else(|| n.to_string(), |i| i.to_string()))
            }
            _ => None,
        }
    }
}

/// One item's entry in the price database. Lua field names are kept short to save space in the
/// file, so each one is renamed to something readable here.
#[derive(Debug, Default, Clone, Deserialize)]
#[serde(default)]
pub struct PriceRec {
    /// Latest lowest unit price, in copper.
    #[serde(rename = "m")]
    pub min: f64,
    /// Quantity for sale.
    #[serde(rename = "q")]
    pub qty: f64,
    /// When the item was last seen (Unix seconds).
    #[serde(rename = "t")]
    pub seen: i64,
    /// Recent price samples, oldest first (at most 14, at least 6 hours apart).
    #[serde(rename = "h")]
    pub history: Vec<f64>,
    /// The time of each sample in `history`. Missing in files written before per-sample times existed.
    #[serde(rename = "ht")]
    pub history_times: Vec<i64>,
    /// Time of the newest sample.
    #[serde(rename = "st")]
    pub sample_time: Option<i64>,
}

impl PriceRec {
    /// Each sample's time, lined up with `history`. Files written before per-sample times existed have none
    /// (all `None`); a shorter list is lined up with the newest samples, which is where the addon puts the
    /// one time it knew (`st`).
    pub fn sample_times(&self) -> Vec<Option<i64>> {
        let n = self.history.len();
        let have = self.history_times.len().min(n);
        let mut out = vec![None; n - have];
        out.extend(self.history_times[..have].iter().map(|&t| Some(t)));
        out
    }

    /// Market value from the last week of samples (`ns.MarketValue(rec.h, rec.ht)`).
    pub fn market_value(&self) -> Option<f64> {
        crate::prices::market_value(&crate::prices::recent_samples(
            &self.history,
            &self.sample_times(),
        ))
    }
}

/// The saved listing ladder for one item (cheapest first). Seller names (`o`) are left out on
/// purpose: serde simply never reads them, as the tooltip and portal never show them.
#[derive(Debug, Default, Clone, Deserialize)]
#[serde(default)]
pub struct Listing {
    #[serde(rename = "t")]
    pub time: i64,
    /// `"commodity"` or `"item"`.
    #[serde(rename = "k")]
    pub kind: Option<String>,
    #[serde(rename = "l")]
    pub rows: Vec<ListingRow>,
}

#[derive(Debug, Default, Clone, Deserialize)]
#[serde(default)]
pub struct ListingRow {
    /// Unit price in copper.
    #[serde(rename = "p")]
    pub price: f64,
    #[serde(rename = "q")]
    pub qty: f64,
}

/// A group: specific items plus saved searches.
#[derive(Debug, Default, Clone, Deserialize)]
#[serde(default)]
pub struct Group {
    pub name: String,
    pub created: Option<i64>,
    pub entries: Vec<GroupEntry>,
}

/// One line of a group. This is an `enum`: a value that is exactly one of several *variants*, each
/// with its own data. In Lua the variant is chosen by the `type` field:
/// `{ type = "item", id = 2447 }` or `{ type = "query", text = "herb mv>5g" }`.
/// `#[serde(tag = "type")]` tells serde to read that field to pick the variant.
#[derive(Debug, Clone, PartialEq, Deserialize)]
#[serde(tag = "type", rename_all = "lowercase")]
pub enum GroupEntry {
    /// One specific item.
    Item { id: ItemId },
    /// A saved search in the Midas query language. Its items change as prices change.
    Query { text: String },
    /// Any type this version doesn't know about, so a newer addon can't break loading.
    #[serde(other)]
    Unknown,
}

/// One scan snapshot.
#[derive(Debug, Default, Clone, Deserialize)]
#[serde(default)]
pub struct Scan {
    pub time: i64,
    /// The AH key the scan was taken on.
    pub realm: Option<String>,
    /// How many rows the game returned.
    pub rows: Option<f64>,
    /// `full`, `quick`, `live-fast`, ...
    pub mode: Option<String>,
    pub items: HashMap<ItemId, ScanItem>,
    /// Where the scan was taken (zone, NPC, server...). Only stored in the archive, never read back.
    /// `serde_json::Value` can hold any shape of data, which is all we need for passing it through.
    pub ctx: Option<serde_json::Value>,
}

/// One item in a scan. In Lua it is a bare list, `{ min, qty, auctions }`, which is compact but
/// unreadable. `#[serde(from = "Vec<f64>")]` says "read a list of numbers, then convert it with the
/// `From` implementation below", so the rest of the code gets named fields.
#[derive(Debug, Default, Clone, Copy, PartialEq, Deserialize)]
#[serde(from = "Vec<f64>")]
pub struct ScanItem {
    pub min: f64,
    pub qty: Option<f64>,
    pub auctions: Option<f64>,
}

// `impl Trait for Type` is how a type gains a *trait*: a named set of abilities. `From<Vec<f64>>`
// is the standard "can be built from a Vec<f64>" ability; serde uses it via the `from` line above.
impl From<Vec<f64>> for ScanItem {
    fn from(v: Vec<f64>) -> Self {
        ScanItem {
            // `.get(i)` returns `Option<&f64>` instead of crashing when the list is shorter.
            min: v.first().copied().unwrap_or(0.0),
            qty: v.get(1).copied(),
            auctions: v.get(2).copied(),
        }
    }
}

/// When each kind of scan last ran on one AH. (Also `Serialize`: the app passes it on to the page as is,
/// and the `rename` below works in both directions, so JSON gets `quickRows` too.)
#[derive(Debug, Default, Clone, Deserialize, Serialize)]
#[serde(default)]
pub struct LastScan {
    pub full: Option<i64>,
    pub quick: Option<i64>,
    #[serde(rename = "quickRows")]
    pub quick_rows: Option<f64>,
    /// Every other key (`zone`, ...), kept as it was. `flatten` means "the leftover keys of *this* table",
    /// not a nested table, so they come back out at the same level when the app sends this to the page.
    #[serde(flatten)]
    pub other: HashMap<String, serde_json::Value>,
}

// ------------------------------------------------------------------------------------------------
// Errors
//
// Rust has no exceptions. A function that can fail returns `Result<T, E>`: either `Ok(value)` or
// `Err(error)`. Here `E` is our own enum listing everything that can go wrong while loading.
// ------------------------------------------------------------------------------------------------

/// Why a SavedVariables file couldn't be loaded.
#[derive(Debug)]
pub enum LoadError {
    /// The file couldn't be read (missing, locked, no permission...).
    Io(PathBuf, std::io::Error),
    /// The Lua code failed to run, or the table didn't have the expected shape.
    Lua(PathBuf, mlua::Error),
    /// The file ran fine but has no `MidasDB` in it.
    NoMidasDb(PathBuf),
}

// `Display` is the trait behind `{}` in `println!`: the message a person reads.
impl fmt::Display for LoadError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        // `match` must cover every variant; the compiler complains if one is forgotten.
        match self {
            LoadError::Io(path, e) => write!(f, "could not read {}: {e}", path.display()),
            LoadError::Lua(path, e) => write!(f, "could not load {}: {e}", path.display()),
            LoadError::NoMidasDb(path) => write!(f, "{} has no MidasDB table", path.display()),
        }
    }
}

// The standard error trait. The empty body accepts its default methods; implementing it lets our
// error work with Rust's general error-handling tools.
impl std::error::Error for LoadError {}

// ------------------------------------------------------------------------------------------------
// Loading
// ------------------------------------------------------------------------------------------------

/// Load the `MidasDB` table from one SavedVariables file.
pub fn load_file(path: &Path) -> Result<MidasDb, LoadError> {
    // `std::fs::read` returns `Result<Vec<u8>, io::Error>`. `map_err` turns its error into our
    // `LoadError::Io`, and `?` returns early with that error if reading failed.
    let source = std::fs::read(path).map_err(|e| LoadError::Io(path.to_path_buf(), e))?;
    let mut db = parse(&source, path)?;
    let account = account_of(path);
    // `values_mut()` hands out a mutable reference to each value in turn, so they can be changed in place.
    for rec in db.chars.values_mut() {
        rec.account = account.clone();
    }
    Ok(db)
}

/// The account folder a SavedVariables file belongs to: `.../Account/<this>/SavedVariables/Midas.lua`.
/// Empty if the path isn't laid out like that.
pub fn account_of(path: &Path) -> String {
    // `parent()` goes up one folder and returns an `Option` (the root has no parent); `and_then` chains
    // the next step only if there was one, so any missing step ends as `None` without an `if` at each level.
    path.parent()
        .and_then(Path::parent)
        .and_then(Path::file_name)
        .map(|name| name.to_string_lossy().into_owned())
        .unwrap_or_default()
}

/// Run the Lua source of a SavedVariables file and convert its `MidasDB` table.
/// `path` is only used in error messages. (Split out from `load_file` so tests can pass text.)
pub fn parse(source: &[u8], path: &Path) -> Result<MidasDb, LoadError> {
    // A closure that wraps an mlua error with the path, used with `map_err` below.
    let lua_err = |e: mlua::Error| LoadError::Lua(path.to_path_buf(), e);

    // A Lua with *no* standard libraries: no `os`, no `io`, no `require`. The file is only data,
    // so it needs nothing, and a damaged or tampered file can't touch the computer.
    let lua = Lua::new_with(StdLib::NONE, LuaOptions::default()).map_err(lua_err)?;
    lua.load(source)
        .set_name(path.display().to_string())
        .exec()
        .map_err(lua_err)?;

    let value: Value = lua.globals().get("MidasDB").map_err(lua_err)?;
    if value.is_nil() {
        return Err(LoadError::NoMidasDb(path.to_path_buf()));
    }
    // `from_value` is serde at work: it walks the Lua table and fills a `MidasDb`.
    // Rust knows which type to build from the function's return type.
    lua.from_value(value).map_err(lua_err)
}

/// The game folder: `WOW_DIR` if set, otherwise [`DEFAULT_WOW_DIR`].
pub fn wow_dir() -> PathBuf {
    // `std::env::var` returns a `Result`; `.ok()` turns it into an `Option` (we don't care why it
    // failed), and `map_or_else` picks the default when there is nothing.
    std::env::var("WOW_DIR")
        .ok()
        .map_or_else(|| PathBuf::from(DEFAULT_WOW_DIR), PathBuf::from)
}

/// Every account's Midas SavedVariables file: `<wow>/WTF/Account/*/SavedVariables/Midas.lua`,
/// sorted by path. Missing folders just mean an empty list.
pub fn saved_files(wow: &Path) -> Vec<PathBuf> {
    let Ok(accounts) = std::fs::read_dir(wow.join("WTF").join("Account")) else {
        return Vec::new(); // `let ... else`: if the pattern doesn't match, run this block instead
    };
    let mut files: Vec<PathBuf> = accounts
        .filter_map(|entry| entry.ok()) // skip entries we couldn't read
        .map(|entry| entry.path().join("SavedVariables").join("Midas.lua"))
        .filter(|path| path.is_file())
        .collect();
    files.sort();
    files
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A tiny SavedVariables file in the same style the game writes, covering every shape we read.
    const SAMPLE: &str = r#"
MidasDB = {
["names"] = {
[2447] = "Peacebloom",
[13510] = "Flask of the Titans",
},
["prices"] = {
["6933|1|Alliance"] = {
[2447] = {
["q"] = 300,
["h"] = {
50000,
48000,
},
["ht"] = {
1000,
30000,
},
["m"] = 48000,
["t"] = 30000,
["st"] = 30000,
},
},
},
["listings"] = {
["6933|1|Alliance"] = {
[2447] = {
["t"] = 30000,
["k"] = "commodity",
["l"] = {
{
["q"] = 33,
["p"] = 47000,
["o"] = "Some Seller",
},
},
},
},
},
["groups"] = {
{
["created"] = 900,
["name"] = "Herbs",
["entries"] = {
{
["id"] = 2447,
["type"] = "item",
},
{
["text"] = "herb mv>5g",
["type"] = "query",
},
{
["type"] = "somethingNew",
},
},
},
},
["scans"] = {
{
["time"] = 30000,
["realm"] = "6933|1|Alliance",
["mode"] = "quick",
["rows"] = 2,
["items"] = {
[2447] = {
48000,
300,
4,
},
[13510] = {
1100000,
},
},
},
},
["lastScan"] = {
["6933|1|Alliance"] = {
["quickRows"] = 30301,
["full"] = 1000,
["quick"] = 30000,
},
},
["log"] = {
"00:41:40 event AUCTION_HOUSE_SHOW",
},
["activeAH"] = "6933|1|Alliance",
["chars"] = {
["Player-6933-00AA"] = {
["name"] = "Goldie",
["server"] = "6933",
["class"] = "DRUID",
["faction"] = "Alliance",
["level"] = 60,
["money"] = 7555095,
["gold"] = {
{
["m"] = 0,
["t"] = 1000,
},
{
["m"] = 7555095,
["t"] = 5000,
},
},
["bags"] = {
[2447] = 30,
},
["bank"] = {
},
["mail"] = {
[2447] = 3,
},
["mailGold"] = 500,
["auctions"] = {
{
["id"] = 2447,
["q"] = 20,
["p"] = 47000,
},
{
["id"] = 13510,
["q"] = 1,
["p"] = 1100000,
["sold"] = true,
},
},
["profs"] = {
{
["name"] = "Alchemy",
["rank"] = 300,
["max"] = 300,
},
},
["seen"] = {
["bags"] = 5000,
},
["updated"] = 5000,
},
},
["recipes"] = {
["Player-6933-00AA"] = {
["name"] = "Goldie",
["profs"] = {
["Alchemy"] = {
["t"] = 4000,
["skill"] = 150,
["max"] = 300,
["list"] = {
[2330] = {
["n"] = "Minor Healing Potion",
["out"] = 118,
["qmin"] = 1,
["qmax"] = 1,
["learned"] = true,
["r"] = {
{ ["id"] = 2447, ["q"] = 1 },
{ ["id"] = 765, ["q"] = 1 },
},
},
[7421] = {
["n"] = "Runed Copper Rod",
["r"] = {
},
},
},
},
},
},
},
["queue"] = {
["Player-6933-00AA"] = {
{ ["id"] = 2330, ["prof"] = "Alchemy", ["n"] = 5 },
},
["Player-6933-00BB"] = {
},
},
["vendor"] = {
[3371] = { ["p"] = 1.35, ["s"] = 200, ["t"] = 4500 },
},
["ledger"] = {
["Player-6933-00AA"] = {
{
["k"] = "buy",
["id"] = 2447,
["n"] = "Peacebloom",
["q"] = 20,
["tot"] = 940000,
["u"] = 47000,
["t"] = 5000,
["ah"] = "6933|1|Alliance",
},
{
["k"] = "sale",
["n"] = "Unknown Thing",
["q"] = 1,
["tot"] = 900,
["cut"] = 45,
["dep"] = 10,
["net"] = 865,
["t"] = 6000,
},
},
},
["probe"] = {
["anything"] = "ignored",
},
}
"#;

    fn sample() -> MidasDb {
        // In tests, `.expect(...)` is fine: it crashes with the message if loading failed,
        // which makes the test fail and shows why.
        parse(SAMPLE.as_bytes(), Path::new("sample.lua")).expect("sample should load")
    }

    #[test]
    fn names_and_active_ah() {
        let db = sample();
        assert_eq!(db.names.get(&2447).map(String::as_str), Some("Peacebloom"));
        assert_eq!(db.active_ah.as_deref(), Some("6933|1|Alliance"));
        assert_eq!(db.log.len(), 1);
    }

    #[test]
    fn price_record_fields() {
        let db = sample();
        let rec = &db.prices["6933|1|Alliance"][&2447];
        assert_eq!(rec.min, 48000.0);
        assert_eq!(rec.qty, 300.0);
        assert_eq!(rec.seen, 30000);
        assert_eq!(rec.history, vec![50000.0, 48000.0]);
        assert_eq!(rec.history_times, vec![1000, 30000]);
        assert_eq!(rec.sample_time, Some(30000));
    }

    #[test]
    fn listings_without_seller_names() {
        let db = sample();
        let l = &db.listings["6933|1|Alliance"][&2447];
        assert_eq!(l.kind.as_deref(), Some("commodity"));
        assert_eq!(l.rows.len(), 1);
        assert_eq!(l.rows[0].price, 47000.0);
    }

    #[test]
    fn group_entries_become_enum_variants() {
        let db = sample();
        let g = &db.groups[0];
        assert_eq!(g.name, "Herbs");
        assert_eq!(
            g.entries,
            vec![
                GroupEntry::Item { id: 2447 },
                GroupEntry::Query {
                    text: "herb mv>5g".to_string()
                },
                GroupEntry::Unknown,
            ]
        );
    }

    #[test]
    fn scan_items_get_names_and_short_lists_still_load() {
        let db = sample();
        let s = &db.scans[0];
        assert_eq!(s.mode.as_deref(), Some("quick"));
        assert_eq!(
            s.items[&2447],
            ScanItem {
                min: 48000.0,
                qty: Some(300.0),
                auctions: Some(4.0)
            }
        );
        assert_eq!(s.items[&13510].qty, None);
        assert_eq!(db.last_scan["6933|1|Alliance"].quick_rows, Some(30301.0));
    }

    #[test]
    fn character_snapshot_fields() {
        let db = sample();
        let c = &db.chars["Player-6933-00AA"];
        assert_eq!(c.name, "Goldie");
        assert_eq!((c.level, c.money, c.mail_gold), (Some(60), 7555095, 500));
        assert_eq!(
            c.gold[1],
            GoldSample {
                time: 5000,
                money: 7555095
            }
        );
        assert_eq!((c.bags[&2447], c.mail[&2447]), (30, 3));
        assert!(c.bank.is_empty(), "an empty Lua table is an empty map");
        assert!(!c.auctions[0].sold && c.auctions[1].sold);
        assert_eq!(c.profs[0].rank, Some(300));
        assert_eq!(c.seen["bags"], 5000);
        assert_eq!(c.account, "", "parse() alone doesn't know the account");
    }

    #[test]
    fn recipes_queue_and_vendor_prices() {
        let db = sample();
        let alchemy = &db.recipes["Player-6933-00AA"].profs["Alchemy"];
        assert_eq!((alchemy.skill, alchemy.max), (Some(150), Some(300)));
        let potion = &alchemy.list[&2330];
        assert_eq!(
            (potion.out, potion.learned, potion.reagents.len()),
            (Some(118), true, 2)
        );
        assert_eq!(potion.reagents[1], Reagent { id: 765, q: 1 });
        let rod = &alchemy.list[&7421];
        assert_eq!(
            (rod.out, rod.learned, rod.reagents.len()),
            (None, false, 0),
            "makes no item, not learned"
        );
        assert_eq!(db.queue["Player-6933-00AA"][0].n, 5);
        assert!(
            db.queue["Player-6933-00BB"].is_empty(),
            "an empty queue is an empty table"
        );
        assert_eq!(db.vendor[&3371].price, 1.35);
    }

    #[test]
    fn ledger_entries() {
        let db = sample();
        let l = &db.ledger["Player-6933-00AA"];
        assert_eq!(l.len(), 2);
        assert_eq!(
            (l[0].kind.as_str(), l[0].id, l[0].qty, l[0].total),
            ("buy", Some(2447), Some(20), Some(940000))
        );
        assert_eq!(
            (l[1].id, l[1].name.as_deref(), l[1].net),
            (None, Some("Unknown Thing"), Some(865))
        );
        assert!(!l[0].unsure);
    }

    #[test]
    fn account_comes_from_the_folder() {
        let p = Path::new("D:/wow/WTF/Account/302628405#2/SavedVariables/Midas.lua");
        assert_eq!(account_of(p), "302628405#2");
        assert_eq!(account_of(Path::new("Midas.lua")), "");
    }

    #[test]
    fn missing_keys_use_defaults() {
        let db = parse(b"MidasDB = {}", Path::new("empty.lua")).unwrap();
        assert!(db.prices.is_empty());
        assert!(db.groups.is_empty());
        assert_eq!(db.active_ah, None);
    }

    #[test]
    fn file_without_midasdb_is_an_error() {
        let err = parse(b"SomethingElse = {}", Path::new("x.lua")).unwrap_err();
        // `matches!` checks whether a value fits a pattern.
        assert!(matches!(err, LoadError::NoMidasDb(_)));
    }

    #[test]
    fn lua_cannot_touch_the_computer() {
        // No `os` library in our sandbox, so this fails instead of running a command.
        let err = parse(b"os.execute('echo hi')", Path::new("evil.lua")).unwrap_err();
        assert!(matches!(err, LoadError::Lua(..)));
    }

    #[test]
    fn missing_file_is_an_io_error() {
        let err = load_file(Path::new("definitely/not/here/Midas.lua")).unwrap_err();
        assert!(matches!(err, LoadError::Io(..)));
        assert!(err.to_string().starts_with("could not read"));
    }
}
