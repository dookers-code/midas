//! Crafting: what each recipe costs, sells for and makes, per character, and the crafting queue.
//!
//! A port of `R.Evaluate`, `R.Rows`, `R.Sort` and `R.ShoppingPlan`'s break-even (`Midas/Crafts.lua`) and of
//! `Q.Summary` (`Midas/Queue.lua`), so the app shows the same numbers as the Craft tab in game. The tests at
//! the bottom are `tests/test_crafts.lua`'s profit tests, one for one.
//!
//! Two differences from the game: the queue's "have" counts come from the character's last bags snapshot
//! (`Chars.lua`), not from the bags right now, and "prices are old" always means older than 24 hours (the
//! game uses the `staleHours` setting, 24 by default).

use std::collections::HashMap;

use serde::Serialize;

use crate::chars;
use crate::data::Data;
use crate::ledger::{self, Paid};
use crate::prices::market_value;
use crate::saved::{CharRecipes, ItemId, Listing, PriceRec, Recipe, VendorPrice};

/// The auction house keeps 5% of a sale.
pub const AH_CUT: f64 = 0.05;
/// The product's lowest listing under 60% of market: someone is dumping, or it's a mistake.
pub const DUMPED: f64 = 0.6;
/// A reagent's lowest listing over 120% of market: expensive right now.
pub const PRICEY: f64 = 1.2;
/// A reagent's lowest listing under 80% of market: a good time to buy.
pub const CHEAP: f64 = 0.8;
/// ...and only when the difference is worth at least 1 silver per craft.
pub const MIN_GAP: f64 = 100.0;
/// Saved listings younger than an hour price "today" by walking up the ladder.
pub const LADDER_AGE: i64 = 3600;
/// Prices older than this get a "scan again" warning.
pub const STALE_SECONDS: i64 = 24 * 3600;

/// Everything a recipe is priced from, borrowed from the loaded data.
///
/// The `'a` is a *lifetime*: a name for "as long as the data these references point to". A struct that
/// holds references must say how long they live, so the compiler can check that a `Prices` never outlives
/// the `Data` it borrows from. Every field here borrows from the same data, so one name is enough.
pub struct Prices<'a> {
    /// One AH's price table (`None` when the character's AH has no prices at all).
    pub db: Option<&'a HashMap<ItemId, PriceRec>>,
    /// The same AH's saved listing ladders.
    pub listings: Option<&'a HashMap<ItemId, Listing>>,
    pub vendor: &'a HashMap<ItemId, VendorPrice>,
    pub names: &'a HashMap<ItemId, String>,
    /// What the items this character holds cost it (from the ledger). Owned, not borrowed: it's worked out
    /// for each character, so there's no data for it to point into.
    pub paid: HashMap<ItemId, Paid>,
    pub now: i64,
}

impl Prices<'_> {
    // `'_` means "some lifetime, I don't need to name it here".

    /// What one item is worth: its market value, or its lowest price when there's no history yet.
    /// Also the price record, for the listed count and scan time.
    fn value(&self, id: ItemId) -> Option<(f64, &PriceRec)> {
        let rec = self.db?.get(&id)?;
        let v = market_value(&rec.history)
            .filter(|&v| v > 0.0)
            .unwrap_or(rec.min);
        (v > 0.0).then_some((v, rec))
    }

    /// The lowest listing from the last scan.
    fn lowest(&self, id: ItemId) -> Option<f64> {
        let rec = self.db?.get(&id)?;
        (rec.min > 0.0).then_some(rec.min)
    }

    /// What `q` of an item costs right now, per item, and where that came from: the listing ladder when
    /// it's fresh, otherwise the lowest listing, otherwise the usual price.
    fn today(&self, id: ItemId, q: u32, usual: f64) -> (f64, &'static str) {
        let ladder = self.listings.and_then(|l| l.get(&id));
        if let Some(ls) = ladder.filter(|ls| self.now - ls.time < LADDER_AGE) {
            if let Some(cost) = ladder_cost(ls, q).filter(|_| q > 0) {
                return (cost / f64::from(q), "ladder");
            }
        }
        match self.lowest(id) {
            Some(low) => (low, "lowest"),
            None => (usual, "usual"),
        }
    }

    fn name(&self, id: Option<ItemId>) -> String {
        match id {
            Some(id) => self
                .names
                .get(&id)
                .cloned()
                .unwrap_or_else(|| format!("item {id}")),
            None => "nothing".into(),
        }
    }
}

/// What buying `q` units costs from saved listings, cheapest first (`Shop.LadderCost`). `None` when the
/// listings don't hold that many.
pub fn ladder_cost(listing: &Listing, q: u32) -> Option<f64> {
    let mut rows: Vec<_> = listing.rows.iter().collect();
    // Prices are floats, which have no total order (NaN), so `sort_by` with `total_cmp` instead of `sort`.
    rows.sort_by(|a, b| a.price.total_cmp(&b.price));
    let mut left = f64::from(q);
    let mut cost = 0.0;
    for r in rows {
        if left <= 0.0 {
            break;
        }
        let take = left.min(if r.qty > 0.0 { r.qty } else { 1.0 });
        cost += take * r.price;
        left -= take;
    }
    (left <= 0.0).then_some(cost)
}

/// How bad a warning is. The order of the variants is the order of severity: deriving `PartialOrd` and
/// `Ord` compares variants by their position, so `Level::Bad > Level::Good`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize)]
#[serde(rename_all = "lowercase")]
pub enum Level {
    Good,
    Warn,
    Bad,
}

#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Warning {
    pub level: Level,
    pub text: String,
    /// `"loses"` for "selling now loses money", which the list's mark leaves out.
    #[serde(skip_serializing_if = "Option::is_none")]
    pub kind: Option<&'static str>,
}

/// One reagent of a recipe, priced.
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Part {
    pub id: ItemId,
    /// From the item-name cache, for the page.
    pub name: Option<String>,
    pub q: u32,
    /// Usual price (market value), or the vendor's when that's cheaper.
    pub each: Option<f64>,
    /// The lowest listing now (none for a vendor buy).
    pub low: Option<f64>,
    /// What one costs today, and from where: `ladder`, `lowest`, `usual` or `vendor`.
    pub today: Option<f64>,
    pub today_from: Option<&'static str>,
    /// `pricey` or `cheap` right now.
    pub tag: Option<&'static str>,
    /// A merchant's price, if one sells it.
    pub vendor: Option<f64>,
    /// `vendor` when the merchant is where to buy it.
    pub source: Option<&'static str>,
    /// What the ones you hold cost you, on average, and how many held that covers (from the ledger).
    pub paid: Option<f64>,
    pub paid_units: Option<u32>,
}

/// Cost, sale and profit of crafting a recipe once (`R.Evaluate`). All money is copper, as floats: an
/// average amount made (1.5) or the AH cut give fractions, which the page rounds.
#[derive(Debug, Clone, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Eval {
    /// Every priced reagent at its usual price.
    pub cost: f64,
    /// Every reagent at today's price; `None` when one has no price.
    pub cost_today: Option<f64>,
    pub parts: Vec<Part>,
    /// Reagents without a price.
    pub missing: Vec<ItemId>,
    /// Worst first.
    pub warn: Vec<Warning>,
    /// How many one craft makes on average.
    pub amount: f64,
    /// The product's market value and lowest listing (one item).
    pub value: Option<f64>,
    pub low: Option<f64>,
    /// What one craft sells for at market, after the AH cut.
    pub sale: Option<f64>,
    /// How many are listed, and when the product was last seen.
    pub listed: Option<f64>,
    pub seen: Option<i64>,
    /// What to list one at: the lowest listing now, never above market value.
    pub sell_at: Option<f64>,
    /// The most all reagents together may cost for one craft to break even at `sell_at`.
    pub budget: Option<f64>,
    /// The lowest price to sell one at without losing money, buying the reagents today.
    pub floor: Option<f64>,
    /// Profit at market (usual prices both ways), and `margin` = profit / cost.
    pub profit: Option<f64>,
    pub margin: Option<f64>,
    /// Profit today: reagents at today's prices, sold at `sell_at`.
    pub now: Option<f64>,
    /// The list's warning mark: the worst warning except "loses money".
    pub flag: Option<Level>,
    /// Reagents at what you paid where the ledger knows (for reagents you hold), else at today's price.
    pub cost_paid: Option<f64>,
    /// Profit today with that cost: what crafting from your stock really makes.
    pub now_paid: Option<f64>,
    /// Whether any reagent used a paid price (otherwise `cost_paid` is just `cost_today`).
    pub uses_paid: bool,
}

/// Price one recipe (`R.Evaluate`).
pub fn evaluate(recipe: &Recipe, p: &Prices) -> Eval {
    let mut e = Eval {
        cost_today: Some(0.0),
        ..Eval::default()
    };
    // A closure that captures nothing, so it can be called while `e` is borrowed elsewhere.
    let warn = |level, text: String, kind| Warning { level, text, kind };
    let mut cost_today = 0.0;
    let mut cost_paid = 0.0;

    for r in &recipe.reagents {
        let q = f64::from(r.q);
        let mut part = Part {
            id: r.id,
            q: r.q,
            name: p.names.get(&r.id).cloned(),
            each: p.value(r.id).map(|(v, _)| v),
            low: p.lowest(r.id),
            ..Part::default()
        };
        // A merchant sells it for less than the auction house: buy it there.
        if let Some(v) = p.vendor.get(&r.id).map(|v| v.price).filter(|&v| v > 0.0) {
            part.vendor = Some(v);
            if part.each.is_none_or(|each| v <= each) {
                part.each = Some(v);
                part.low = None;
                part.source = Some("vendor");
            }
        }
        if let (Some(each), Some(low)) = (part.each, part.low) {
            if low > each * PRICEY && (low - each) * q >= MIN_GAP {
                part.tag = Some("pricey");
                e.warn.push(warn(
                    Level::Warn,
                    format!(
                        "{} costs more than usual right now ({}, market {}): buy only what you need.",
                        p.name(Some(r.id)),
                        money(low),
                        money(each)
                    ),
                    None,
                ));
            } else if low < each * CHEAP && (each - low) * q >= MIN_GAP {
                part.tag = Some("cheap");
                e.warn.push(warn(
                    Level::Good,
                    format!(
                        "{} is cheap right now ({}, market {}): a good time to stock up.",
                        p.name(Some(r.id)),
                        money(low),
                        money(each)
                    ),
                    None,
                ));
            }
        }
        // Today's price: the vendor's when that's where it's bought, else what the AH asks right now.
        if part.source == Some("vendor") {
            part.today = part.each;
            part.today_from = Some("vendor");
        } else if let Some(each) = part.each {
            let (today, from) = p.today(r.id, r.q, each);
            part.today = Some(today);
            part.today_from = Some(from);
        }
        if let Some(paid) = p.paid.get(&r.id) {
            part.paid = Some(paid.each);
            part.paid_units = Some(paid.units);
        }
        match (part.each, part.today) {
            (Some(each), Some(today)) => {
                e.cost += each * q;
                cost_today += today * q;
                // `Option::or`: the paid price if there is one, else today's.
                cost_paid += part.paid.or(part.today).unwrap_or(today) * q;
                e.uses_paid |= part.paid.is_some();
            }
            _ => {
                e.missing.push(r.id);
                e.warn.push(warn(
                    Level::Bad,
                    format!(
                        "No price for {} yet: scan it before trusting this recipe.",
                        p.name(Some(r.id))
                    ),
                    None,
                ));
            }
        }
        e.parts.push(part);
    }

    let qmin = recipe.qmin.unwrap_or(1.0);
    e.amount = (qmin + recipe.qmax.unwrap_or(qmin)) / 2.0;
    let keep = 1.0 - AH_CUT;
    match recipe.out.and_then(|id| p.value(id)) {
        Some((value, rec)) => {
            let low = recipe.out.and_then(|id| p.lowest(id));
            e.value = Some(value);
            e.low = low;
            e.sale = Some(value * e.amount * keep);
            e.listed = Some(rec.qty);
            e.seen = Some(rec.seen);
            let sell_at = value.min(low.unwrap_or(value));
            e.sell_at = Some(sell_at);
            e.budget = Some(sell_at * e.amount * keep);
        }
        None => e.warn.push(warn(
            Level::Bad,
            format!(
                "No price for {} yet: scan it to see what it sells for.",
                p.name(recipe.out)
            ),
            None,
        )),
    }
    e.cost_today = e.missing.is_empty().then_some(cost_today);
    e.cost_paid = e.missing.is_empty().then_some(cost_paid);
    if let Some(ct) = e.cost_today.filter(|_| e.amount > 0.0) {
        e.floor = Some(ct / (e.amount * keep));
    }
    if let (Some(sale), true) = (e.sale, e.missing.is_empty()) {
        e.profit = Some(sale - e.cost);
        e.now = match (e.budget, e.cost_today) {
            (Some(b), Some(ct)) => Some(b - ct),
            _ => None,
        };
        e.now_paid = match (e.budget, e.cost_paid) {
            (Some(b), Some(cp)) => Some(b - cp),
            _ => None,
        };
        if e.cost > 0.0 {
            e.margin = Some((sale - e.cost) / e.cost);
        }
    }

    if let (Some(low), Some(value)) = (e.low, e.value) {
        if low < value * DUMPED && (value - low) * e.amount >= MIN_GAP {
            e.warn.push(warn(
                Level::Warn,
                format!(
                    "The lowest listing is far under market ({}, market {}): someone may be dumping, or it's \
                     a mistake. Check the auction house before crafting.",
                    money(low),
                    money(value)
                ),
                None,
            ));
        }
    }
    if let (Some(low), Some(floor)) = (e.low, e.floor) {
        if low < floor {
            e.warn.push(warn(
                Level::Bad,
                format!(
                    "Selling now loses money: the lowest listing is {}, and you need at least {} per item. \
                     Wait, or craft something else.",
                    money(low),
                    money(floor)
                ),
                Some("loses"),
            ));
        }
    }
    if let Some(seen) = e.seen.filter(|&s| p.now - s > STALE_SECONDS) {
        e.warn.push(warn(
            Level::Warn,
            format!(
                "Prices are from {}: scan again before buying.",
                ago(p.now - seen)
            ),
            None,
        ));
    }

    // Worst first. `sort_by_key` is *stable*: warnings of the same level keep their order.
    // `std::cmp::Reverse` flips the order, so the highest level comes first.
    e.warn.sort_by_key(|w| std::cmp::Reverse(w.level));
    e.flag = e
        .warn
        .iter()
        .find(|w| w.kind != Some("loses"))
        .map(|w| w.level);
    e
}

/// The most one of each reagent may cost, with the others at their usual price, before the craft stops
/// making money at today's sale price (`R.ShoppingPlan`'s `limit`). Never below zero. Empty when the
/// recipe has no sale price or a reagent has no price.
pub fn break_even(e: &Eval) -> HashMap<ItemId, f64> {
    let mut out = HashMap::new();
    let Some(budget) = e.budget.filter(|_| e.missing.is_empty()) else {
        return out;
    };
    // A reagent can fill two slots: add its amounts up first.
    let mut per_craft: HashMap<ItemId, (u32, Option<f64>)> = HashMap::new();
    for part in &e.parts {
        let entry = per_craft.entry(part.id).or_insert((0, part.each));
        entry.0 += part.q;
    }
    for (id, (q, each)) in per_craft {
        if let Some(each) = each.filter(|_| q > 0) {
            let q = f64::from(q);
            out.insert(id, ((budget - (e.cost - each * q)) / q).max(0.0));
        }
    }
    out
}

/// One recipe of a character, priced: what the recipe list shows.
#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RecipeRow {
    pub id: u32,
    pub name: String,
    pub prof: String,
    pub learned: bool,
    pub out: Option<ItemId>,
    /// The break-even per reagent, for the detail view.
    pub limits: HashMap<ItemId, f64>,
    /// `flatten` puts the evaluation's fields next to these, not under an `eval` key.
    #[serde(flatten)]
    pub eval: Eval,
}

/// A character's recipes, priced (`R.Rows`). Recipes that make no item are left out: there's nothing to
/// sell. `known_only` keeps only learned recipes; `prof` keeps one profession.
pub fn rows(
    char: &CharRecipes,
    p: &Prices,
    known_only: bool,
    prof: Option<&str>,
) -> Vec<RecipeRow> {
    let mut out = Vec::new();
    for (prof_name, pr) in &char.profs {
        if prof.is_some_and(|want| want != prof_name) {
            continue;
        }
        for (&id, recipe) in &pr.list {
            if recipe.out.is_none() || (known_only && !recipe.learned) {
                continue;
            }
            let eval = evaluate(recipe, p);
            out.push(RecipeRow {
                id,
                name: recipe
                    .name
                    .clone()
                    .unwrap_or_else(|| format!("recipe {id}")),
                prof: prof_name.clone(),
                learned: recipe.learned,
                out: recipe.out,
                limits: break_even(&eval),
                eval,
            });
        }
    }
    out
}

/// Sort rows by `now`, `profit`, `margin`, `cost`, `sale`, `nowPaid` (profit on your stock) or `name` (`R.Sort`). Rows without that number
/// go last either way; ties go by name.
pub fn sort(rows: &mut [RecipeRow], by: &str, desc: bool) {
    if by == "name" {
        rows.sort_by(|a, b| {
            let o = a.name.cmp(&b.name).then(a.id.cmp(&b.id));
            if desc {
                o.reverse()
            } else {
                o
            }
        });
        return;
    }
    let key = |r: &RecipeRow| match by {
        "profit" => r.eval.profit,
        "margin" => r.eval.margin,
        "cost" => Some(r.eval.cost),
        "sale" => r.eval.sale,
        "nowPaid" => r.eval.now_paid.filter(|_| r.eval.uses_paid),
        _ => r.eval.now,
    };
    rows.sort_by(|a, b| match (key(a), key(b)) {
        (Some(x), Some(y)) => {
            let o = if desc {
                y.total_cmp(&x)
            } else {
                x.total_cmp(&y)
            };
            o.then_with(|| a.name.cmp(&b.name))
        }
        (Some(_), None) => std::cmp::Ordering::Less, // a number before no number, ascending or not
        (None, Some(_)) => std::cmp::Ordering::Greater,
        (None, None) => a.name.cmp(&b.name),
    });
}

// ------------------------------------------------------------------------------------------------
// The queue
// ------------------------------------------------------------------------------------------------

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct QueueItem {
    pub id: u32,
    pub prof: String,
    /// Crafts left.
    pub n: u32,
    /// `None` when the recipe isn't recorded (the profession window wasn't opened since).
    pub recipe: Option<RecipeRow>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct QueueReagent {
    pub id: ItemId,
    pub name: Option<String>,
    pub need: u32,
    /// In the bags at the last snapshot.
    pub have: u32,
    pub buy: u32,
    /// Each, today and usually.
    pub today: Option<f64>,
    pub usual: Option<f64>,
    pub vendor: Option<f64>,
    /// What the ones you hold cost you (from the ledger).
    pub paid: Option<f64>,
    /// The lowest break-even of the recipes that use it, so no craft loses money.
    pub limit: Option<f64>,
}

#[derive(Debug, Clone, Default, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct QueueView {
    pub entries: Vec<QueueItem>,
    /// In the order they first appear.
    pub reagents: Vec<QueueReagent>,
    /// What the missing reagents cost today; `None` when one has no price.
    pub buy_cost: Option<f64>,
    /// Every reagent for every craft at today's prices.
    pub all_cost: Option<f64>,
    /// Everything sold at today's price, after the AH cut.
    pub sale: Option<f64>,
    pub profit: Option<f64>,
    /// Every reagent: the ones you have at what you paid (where known), the rest at today's prices.
    pub all_cost_paid: Option<f64>,
    pub profit_paid: Option<f64>,
    /// When the bags were last seen (the "have" column's age).
    pub bags_seen: Option<i64>,
}

/// The queue, priced (`Q.Summary`). `have` = item counts in the bags.
pub fn queue(
    list: &[crate::saved::QueueEntry],
    char: Option<&CharRecipes>,
    p: &Prices,
    have: &HashMap<ItemId, u32>,
) -> QueueView {
    let mut out = QueueView {
        buy_cost: Some(0.0),
        all_cost: Some(0.0),
        all_cost_paid: Some(0.0),
        sale: Some(0.0),
        ..QueueView::default()
    };
    // Reagent ID -> its position in `out.reagents`, to add up a reagent used by several recipes.
    let mut index: HashMap<ItemId, usize> = HashMap::new();
    for it in list {
        let recipe = char
            .and_then(|c| c.profs.get(&it.prof))
            .and_then(|pr| pr.list.get(&it.id));
        let Some(recipe) = recipe else {
            out.entries.push(QueueItem {
                id: it.id,
                prof: it.prof.clone(),
                n: it.n,
                recipe: None,
            });
            continue;
        };
        let eval = evaluate(recipe, p);
        let limits = break_even(&eval);
        for part in &eval.parts {
            let i = *index.entry(part.id).or_insert_with(|| {
                out.reagents.push(QueueReagent {
                    id: part.id,
                    name: p.names.get(&part.id).cloned(),
                    today: part.today,
                    usual: part.each,
                    paid: part.paid,
                    vendor: if part.source == Some("vendor") {
                        part.each
                    } else {
                        None
                    },
                    ..QueueReagent::default()
                });
                out.reagents.len() - 1
            });
            let r = &mut out.reagents[i];
            r.need += part.q * it.n;
            if let Some(&lim) = limits.get(&part.id) {
                if r.limit.is_none_or(|old| lim < old) {
                    r.limit = Some(lim);
                }
            }
        }
        out.sale = match (out.sale, eval.budget) {
            (Some(s), Some(b)) => Some(s + b * f64::from(it.n)),
            _ => None,
        };
        out.entries.push(QueueItem {
            id: it.id,
            prof: it.prof.clone(),
            n: it.n,
            recipe: Some(RecipeRow {
                id: it.id,
                name: recipe
                    .name
                    .clone()
                    .unwrap_or_else(|| format!("recipe {}", it.id)),
                prof: it.prof.clone(),
                learned: recipe.learned,
                out: recipe.out,
                limits,
                eval,
            }),
        });
    }
    for r in &mut out.reagents {
        r.have = have.get(&r.id).copied().unwrap_or(0);
        r.buy = r.need.saturating_sub(r.have);
        match r.today {
            Some(today) => {
                out.all_cost = out.all_cost.map(|c| c + today * f64::from(r.need));
                out.buy_cost = out.buy_cost.map(|c| c + today * f64::from(r.buy));
                let used = r.need.min(r.have); // from the bags; the rest is bought today
                let paid =
                    r.paid.unwrap_or(today) * f64::from(used) + today * f64::from(r.need - used);
                out.all_cost_paid = out.all_cost_paid.map(|c| c + paid);
            }
            None => {
                out.all_cost = None;
                out.buy_cost = None;
                out.all_cost_paid = None;
            }
        }
    }
    if out.entries.is_empty() {
        out.sale = None;
    }
    if let (Some(s), Some(c)) = (out.sale, out.all_cost) {
        out.profit = Some(s - c);
    }
    if let (Some(s), Some(c)) = (out.sale, out.all_cost_paid) {
        out.profit_paid = Some(s - c);
    }
    out
}

// ------------------------------------------------------------------------------------------------
// What the page gets, from the loaded data
// ------------------------------------------------------------------------------------------------

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ProfSummary {
    pub name: String,
    pub skill: Option<u32>,
    pub max: Option<u32>,
    /// Recipes that make an item, and how many of those are learned.
    pub recipes: usize,
    pub known: usize,
    /// When the profession window was last read.
    pub t: i64,
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CraftChar {
    pub guid: String,
    pub name: String,
    /// The AH its recipes are priced on.
    pub ah: Option<String>,
    pub profs: Vec<ProfSummary>,
    /// Crafts waiting in the queue.
    pub queued: u32,
}

/// The AH a character's recipes are priced on: its own (from the character snapshot), else the active one.
fn ah_of<'a>(data: &'a Data, guid: &str) -> Option<&'a str> {
    data.db
        .chars
        .get(guid)
        .and_then(|rec| chars::ah_for(data, rec))
        .or(data.db.active_ah.as_deref())
}

/// Prices for a character, borrowed from `data`, with what the items it holds cost it (bags, bank and mail
/// from its snapshot, matched against its own buys in the ledger).
pub fn prices_for<'a>(data: &'a Data, guid: &str, now: i64) -> Prices<'a> {
    let ah = ah_of(data, guid);
    let mut stock: HashMap<ItemId, u32> = HashMap::new();
    if let Some(rec) = data.db.chars.get(guid) {
        for place in [&rec.bags, &rec.bank, &rec.mail] {
            for (&id, &n) in place {
                *stock.entry(id).or_insert(0) += n;
            }
        }
    }
    let buys = data.db.ledger.get(guid).map_or(&[][..], |l| l.as_slice());
    Prices {
        paid: ledger::paid_for_stock(buys, &stock),
        db: ah.and_then(|k| data.db.prices.get(k)),
        listings: ah.and_then(|k| data.db.listings.get(k)),
        vendor: &data.db.vendor,
        names: &data.db.names,
        now,
    }
}

/// Every character with recorded recipes, by name.
pub fn overview(data: &Data) -> Vec<CraftChar> {
    let mut out: Vec<CraftChar> = data
        .db
        .recipes
        .iter()
        .map(|(guid, c)| {
            let mut profs: Vec<ProfSummary> = c
                .profs
                .iter()
                .map(|(name, pr)| {
                    let makes: Vec<&Recipe> =
                        pr.list.values().filter(|r| r.out.is_some()).collect();
                    ProfSummary {
                        name: name.clone(),
                        skill: pr.skill,
                        max: pr.max,
                        recipes: makes.len(),
                        known: makes.iter().filter(|r| r.learned).count(),
                        t: pr.t,
                    }
                })
                .collect();
            profs.sort_by(|a, b| a.name.cmp(&b.name));
            CraftChar {
                guid: guid.clone(),
                // The snapshot's name, then the one the recipe recorder saved, then the GUID.
                name: data
                    .db
                    .chars
                    .get(guid)
                    .map(|r| r.name.clone())
                    .or_else(|| c.name.clone())
                    .unwrap_or_else(|| guid.clone()),
                ah: ah_of(data, guid).map(String::from),
                profs,
                queued: data
                    .db
                    .queue
                    .get(guid)
                    .map_or(0, |q| q.iter().map(|e| e.n).sum()),
            }
        })
        .collect();
    out.sort_by(|a, b| a.name.cmp(&b.name));
    out
}

/// A character's recipes for the list, sorted.
pub fn recipe_rows(
    data: &Data,
    guid: &str,
    prof: Option<&str>,
    known_only: bool,
    by: &str,
    desc: bool,
    now: i64,
) -> Vec<RecipeRow> {
    let Some(char) = data.db.recipes.get(guid) else {
        return Vec::new();
    };
    let mut out = rows(char, &prices_for(data, guid, now), known_only, prof);
    sort(&mut out, by, desc);
    out
}

/// A character's queue, priced, with "have" from its last bags snapshot.
pub fn queue_view(data: &Data, guid: &str, now: i64) -> QueueView {
    let empty = HashMap::new();
    let rec = data.db.chars.get(guid);
    let bags = rec.map_or(&empty, |r| &r.bags);
    let list = data.db.queue.get(guid).map_or(&[][..], |q| q.as_slice());
    let mut v = queue(
        list,
        data.db.recipes.get(guid),
        &prices_for(data, guid, now),
        bags,
    );
    v.bags_seen = rec.and_then(|r| r.seen.get("bags").copied());
    v
}

// ------------------------------------------------------------------------------------------------
// Text for warnings
// ------------------------------------------------------------------------------------------------

/// Copper as "1g 2s 3c" (the page's `moneyText`).
pub fn money(c: f64) -> String {
    let c = c.round().max(0.0) as u64;
    let (g, s, cp) = (c / 10000, c / 100 % 100, c % 100);
    let mut out = String::new();
    if g > 0 {
        out += &format!("{g}g ");
    }
    if g > 0 || s > 0 {
        out += &format!("{s}s ");
    }
    out + &format!("{cp}c")
}

/// "3d ago" for an age in seconds (the page's `ago`).
fn ago(secs: i64) -> String {
    match secs {
        s if s < 90 => "just now".into(),
        s if s < 5400 => format!("{}m ago", (s as f64 / 60.0).round()),
        s if s < 172_800 => format!("{}h ago", (s as f64 / 3600.0).round()),
        s => format!("{}d ago", (s as f64 / 86400.0).round()),
    }
}

#[cfg(test)]
mod tests {
    //! `tests/test_crafts.lua`'s profit tests. Its price database: Peacebloom (2447) market 50 / lowest 40,
    //! Silverleaf (765) no history / lowest 30, Empty Vial (3371) 20, Minor Healing Potion (118) 200, scanned
    //! 2 hours ago, and a cheap product (1000) at 50.
    use super::*;
    use crate::saved::{ListingRow, ProfRecipes, QueueEntry, Reagent};

    const NOW: i64 = 1_700_000_000;

    fn rec(min: f64, history: &[f64], qty: f64, seen: i64) -> PriceRec {
        PriceRec {
            min,
            history: history.to_vec(),
            qty,
            seen,
            ..PriceRec::default()
        }
    }

    fn price_db() -> HashMap<ItemId, PriceRec> {
        HashMap::from([
            (2447, rec(40.0, &[50.0], 900.0, NOW)),
            (765, rec(30.0, &[], 500.0, NOW)),
            (3371, rec(20.0, &[20.0], 100.0, NOW)),
            (118, rec(200.0, &[200.0], 40.0, NOW - 7200)),
            (1000, rec(50.0, &[50.0], 5.0, NOW)),
        ])
    }

    fn recipe(name: &str, out: Option<ItemId>, reagents: &[(ItemId, u32)]) -> Recipe {
        Recipe {
            name: Some(name.into()),
            out,
            qmin: Some(1.0),
            qmax: Some(1.0),
            learned: true,
            reagents: reagents.iter().map(|&(id, q)| Reagent { id, q }).collect(),
        }
    }

    fn potion() -> Recipe {
        recipe(
            "Minor Healing Potion",
            Some(118),
            &[(2447, 1), (765, 2), (3371, 1)],
        )
    }

    /// Owns everything a `Prices` borrows, so each test can change a price and price again.
    #[derive(Default)]
    struct World {
        db: HashMap<ItemId, PriceRec>,
        listings: HashMap<ItemId, Listing>,
        vendor: HashMap<ItemId, VendorPrice>,
        names: HashMap<ItemId, String>,
        paid: HashMap<ItemId, Paid>,
    }

    impl World {
        fn new() -> World {
            World {
                db: price_db(),
                ..World::default()
            }
        }
        fn prices(&self) -> Prices<'_> {
            Prices {
                db: Some(&self.db),
                listings: Some(&self.listings),
                vendor: &self.vendor,
                names: &self.names,
                paid: self.paid.clone(),
                now: NOW,
            }
        }
        fn eval(&self, r: &Recipe) -> Eval {
            evaluate(r, &self.prices())
        }
        fn min(&mut self, id: ItemId, min: f64) {
            self.db.get_mut(&id).unwrap().min = min;
        }
    }

    fn close(a: Option<f64>, b: f64) -> bool {
        a.is_some_and(|a| (a - b).abs() < 1e-9)
    }

    #[test]
    fn cost_sale_profit() {
        let e = World::new().eval(&potion());
        assert_eq!(e.cost, 130.0, "50 + 2x30 + 20");
        assert_eq!(e.sale, Some(190.0), "200 x 0.95");
        assert_eq!(e.profit, Some(60.0));
        assert!(close(e.margin, 60.0 / 130.0));
        assert_eq!(
            (e.parts.len(), e.parts[1].id, e.parts[1].each),
            (3, 765, Some(30.0))
        );
        assert_eq!((e.listed, e.seen), (Some(40.0), Some(NOW - 7200)));
    }

    #[test]
    fn several_made_per_craft() {
        let mut multi = recipe("Multi", Some(1000), &[(3371, 1)]);
        multi.qmin = Some(2.0);
        multi.qmax = Some(4.0);
        assert_eq!(World::new().eval(&multi).sale, Some(142.5), "3 x 50 x 0.95");
    }

    #[test]
    fn missing_prices() {
        let w = World::new();
        let e = w.eval(&recipe("Mystery", Some(118), &[(2447, 1), (4242, 1)]));
        assert_eq!(
            (e.profit, e.missing.clone(), e.cost),
            (None, vec![4242], 50.0)
        );
        assert_eq!(e.flag, Some(Level::Bad));
        assert!(e.warn[0].text.contains("item 4242"));
        assert_eq!(
            (e.floor, e.now),
            (None, None),
            "no floor or profit now without every price"
        );
        let e = w.eval(&recipe("X", Some(4243), &[(2447, 1)]));
        assert_eq!((e.sale, e.profit), (None, None), "a product with no price");
        let none = Prices {
            db: None,
            ..w.prices()
        };
        assert_eq!(
            evaluate(&potion(), &none).profit,
            None,
            "no price database at all"
        );
    }

    #[test]
    fn rows_filter_and_sort() {
        let mut list = HashMap::from([
            (1, potion()),
            (2, recipe("Loser", Some(1000), &[(2447, 2)])),
            (3, recipe("Unknown recipe", Some(118), &[(2447, 1)])),
            (4, recipe("Enchant", None, &[(2447, 1)])),
            (5, recipe("Mystery", Some(118), &[(2447, 1), (4242, 1)])),
        ]);
        list.get_mut(&3).unwrap().learned = false;
        let char = CharRecipes {
            name: Some("Goldie".into()),
            profs: HashMap::from([
                (
                    "Alchemy".into(),
                    ProfRecipes {
                        list,
                        ..ProfRecipes::default()
                    },
                ),
                (
                    "Cooking".into(),
                    ProfRecipes {
                        list: HashMap::from([(9, recipe("Snack", Some(1000), &[(3371, 1)]))]),
                        ..ProfRecipes::default()
                    },
                ),
            ]),
        };
        let w = World::new();
        let names = |rows: &[RecipeRow]| {
            rows.iter()
                .map(|r| r.name.as_str())
                .collect::<Vec<_>>()
                .join(",")
        };
        let mut r = rows(&char, &w.prices(), true, None);
        sort(&mut r, "profit", true);
        assert_eq!(
            names(&r),
            "Minor Healing Potion,Snack,Loser,Mystery",
            "known only, best first, unpriced last"
        );
        assert_eq!(r[1].prof, "Cooking");
        assert_eq!(
            rows(&char, &w.prices(), false, Some("Alchemy")).len(),
            4,
            "all of one profession"
        );
        sort(&mut r, "profit", false);
        assert_eq!(
            (r[0].name.as_str(), r[3].name.as_str()),
            ("Loser", "Mystery"),
            "ascending: unpriced still last"
        );
        sort(&mut r, "name", false);
        assert_eq!((r[0].name.as_str(), r[3].name.as_str()), ("Loser", "Snack"));
    }

    #[test]
    fn today_versus_market() {
        let mut w = World::new();
        let e = w.eval(&potion());
        assert_eq!(
            (e.cost_today, e.cost),
            (Some(120.0), 130.0),
            "each reagent's lowest: 40 + 60 + 20"
        );
        assert_eq!(
            (e.parts[0].today, e.parts[0].today_from),
            (Some(40.0), Some("lowest"))
        );
        assert_eq!(
            (e.sell_at, e.now, e.profit),
            (Some(200.0), Some(70.0), Some(60.0))
        );
        assert!(close(e.floor, 120.0 / 0.95));
        assert_eq!(e.budget, Some(190.0));
        assert!(e.warn.is_empty() && e.flag.is_none());

        w.min(118, 160.0);
        let e = w.eval(&potion());
        assert_eq!(
            e.sell_at,
            Some(160.0),
            "undercut market: sell at the lowest"
        );
        assert!(
            close(e.now, 32.0) && e.profit == Some(60.0),
            "160 x 0.95 - 120"
        );
        assert_eq!(e.flag, None, "20% under market isn't dumping");

        w.min(118, 300.0);
        assert_eq!(w.eval(&potion()).sell_at, Some(200.0), "never above market");
    }

    #[test]
    fn listing_ladder() {
        let mut w = World::new();
        let ladder = |t, rows: &[(f64, f64)]| Listing {
            time: t,
            rows: rows
                .iter()
                .map(|&(price, qty)| ListingRow { price, qty })
                .collect(),
            ..Listing::default()
        };
        // 2 Silverleaf from 25c x1 and 40c x5 = 65c, so 32.5c each
        w.listings
            .insert(765, ladder(NOW - 600, &[(40.0, 5.0), (25.0, 1.0)]));
        let e = w.eval(&potion());
        assert_eq!(
            (e.parts[1].today, e.parts[1].today_from),
            (Some(32.5), Some("ladder"))
        );
        assert_eq!(e.cost_today, Some(125.0));
        w.listings
            .insert(765, ladder(NOW - 7200, &[(40.0, 5.0), (25.0, 1.0)]));
        assert_eq!(
            w.eval(&potion()).parts[1].today_from,
            Some("lowest"),
            "older than an hour"
        );
        w.listings.insert(765, ladder(NOW, &[(25.0, 1.0)]));
        assert_eq!(
            w.eval(&potion()).parts[1].today_from,
            Some("lowest"),
            "too short for the amount"
        );
    }

    #[test]
    fn dumping_and_losing_money() {
        let mut w = World::new();
        w.min(118, 100.0);
        let e = w.eval(&potion());
        assert!(e.warn.iter().any(|x| x.text.contains("far under market")));
        assert!(
            e.warn[0].level == Level::Bad && e.warn[0].text.contains("Selling now loses money")
        );
        assert_eq!(
            e.flag,
            Some(Level::Warn),
            "the mark shows dumping, not 'loses money'"
        );
        assert!(e.now.unwrap() < 0.0);
        w.min(118, 125.0); // under the 126.3 floor, over 60% of market
        let e = w.eval(&potion());
        assert_eq!((e.warn[0].kind, e.flag), (Some("loses"), None));
    }

    #[test]
    fn pricey_and_cheap_reagents() {
        let mut w = World::new();
        w.min(2447, 70.0);
        let e = w.eval(&potion());
        assert_eq!(
            (e.parts[0].tag, e.flag),
            (None, None),
            "a copper-sized swing isn't worth a note"
        );
        w.db.get_mut(&2447).unwrap().history = vec![5000.0];
        w.min(2447, 7000.0);
        let e = w.eval(&potion());
        assert_eq!(
            (e.parts[0].tag, e.flag),
            (Some("pricey"), Some(Level::Warn))
        );
        assert!(e
            .warn
            .iter()
            .any(|x| x.text.contains("costs more than usual")));
        w.min(2447, 3000.0);
        let e = w.eval(&potion());
        assert_eq!((e.parts[0].tag, e.flag), (Some("cheap"), Some(Level::Good)));
        assert_eq!(
            (e.parts[0].low, e.parts[0].each),
            (Some(3000.0), Some(5000.0))
        );
    }

    #[test]
    fn old_prices() {
        let mut w = World::new();
        w.db.get_mut(&118).unwrap().seen = NOW - 3 * 86400;
        let e = w.eval(&potion());
        assert_eq!(e.flag, Some(Level::Warn));
        assert!(e.warn[0].text.contains("scan again"), "{}", e.warn[0].text);
    }

    #[test]
    fn break_even_per_reagent() {
        let e = World::new().eval(&potion());
        let lim = break_even(&e);
        // budget 190, reagents 130 at usual prices: Peacebloom x1 190 - (130 - 50) = 110,
        // Silverleaf x2 (190 - (130 - 60)) / 2 = 60
        assert_eq!((lim[&2447], lim[&765]), (110.0, 60.0));
        let losing = Eval {
            parts: vec![Part {
                id: 1,
                q: 1,
                each: Some(100.0),
                ..Part::default()
            }],
            cost: 100.0,
            budget: Some(40.0),
            ..Eval::default()
        };
        assert_eq!(
            break_even(&losing)[&1],
            40.0,
            "below the usual price when it loses even at market"
        );
        let hopeless = Eval {
            parts: vec![
                Part {
                    id: 1,
                    q: 1,
                    each: Some(100.0),
                    ..Part::default()
                },
                Part {
                    id: 2,
                    q: 1,
                    each: Some(100.0),
                    ..Part::default()
                },
            ],
            cost: 200.0,
            budget: Some(50.0),
            ..Eval::default()
        };
        assert_eq!(break_even(&hopeless)[&1], 0.0, "never below zero");
        let twice = Eval {
            parts: vec![
                Part {
                    id: 1,
                    q: 2,
                    each: Some(5.0),
                    ..Part::default()
                },
                Part {
                    id: 1,
                    q: 1,
                    each: Some(5.0),
                    ..Part::default()
                },
            ],
            cost: 15.0,
            budget: Some(30.0),
            ..Eval::default()
        };
        assert_eq!(
            break_even(&twice)[&1],
            10.0,
            "a reagent in two slots counts once: 30 / 3"
        );
        assert!(
            break_even(&Eval::default()).is_empty(),
            "no sale price: no break-even"
        );
    }

    #[test]
    fn vendor_prices() {
        let mut w = World::new();
        let v = |price| VendorPrice {
            price,
            stack: 1,
            time: NOW,
        };
        w.vendor.insert(3371, v(4.0));
        let e = w.eval(&potion());
        assert_eq!(
            (e.parts[2].each, e.parts[2].source),
            (Some(4.0), Some("vendor"))
        );
        assert_eq!(e.cost, 114.0, "50 + 60 + 4");
        assert_eq!((e.parts[2].low, e.parts[2].tag), (None, None));
        w.vendor.insert(3371, v(100.0));
        let e = w.eval(&potion());
        assert_eq!(
            (e.parts[2].each, e.parts[2].source, e.parts[2].vendor),
            (Some(20.0), None, Some(100.0))
        );
        w.vendor = HashMap::from([(4242, v(7.0))]);
        let e = w.eval(&recipe("Mystery", Some(118), &[(2447, 1), (4242, 1)]));
        assert!(
            e.missing.is_empty() && e.parts[1].each == Some(7.0) && e.profit.is_some(),
            "only a vendor sells it"
        );
    }

    #[test]
    fn queue_adds_up_reagents() {
        let w = World::new();
        let char = CharRecipes {
            profs: HashMap::from([(
                "Alchemy".into(),
                ProfRecipes {
                    list: HashMap::from([
                        (1, potion()),
                        (2, recipe("Loser", Some(1000), &[(2447, 2)])),
                    ]),
                    ..ProfRecipes::default()
                },
            )]),
            ..CharRecipes::default()
        };
        let q = |id, n| QueueEntry {
            id,
            prof: "Alchemy".into(),
            n,
        };
        let have = HashMap::from([(2447, 4), (3371, 10)]);
        let v = queue(
            &[q(1, 3), q(2, 1), q(99, 1)],
            Some(&char),
            &w.prices(),
            &have,
        );
        assert_eq!(v.entries.len(), 3);
        assert!(
            v.entries[2].recipe.is_none(),
            "a recipe that isn't recorded"
        );
        let ids: Vec<ItemId> = v.reagents.iter().map(|r| r.id).collect();
        assert_eq!(ids, vec![2447, 765, 3371], "in the order they first appear");
        let pb = &v.reagents[0];
        assert_eq!(
            (pb.need, pb.have, pb.buy),
            (5, 4, 1),
            "3 + 2 needed, 4 in the bags"
        );
        assert_eq!(v.reagents[2].buy, 0, "more than enough vials");
        // Peacebloom: potion's break-even 110, Loser's (47.5 - (100 - 100)) / 2 = 23.75: the lower one
        assert_eq!(pb.limit, Some(23.75));
        // today: Peacebloom 40 x 5 + Silverleaf 30 x 6 + Vial 20 x 3 = 440; buying: 40 + 180 + 0 = 220
        assert_eq!((v.all_cost, v.buy_cost), (Some(440.0), Some(220.0)));
        // sale: potion budget 190 x 3 + Loser 47.5 x 1 = 617.5
        assert_eq!((v.sale, v.profit), (Some(617.5), Some(177.5)));
        let empty = queue(&[], Some(&char), &w.prices(), &have);
        assert_eq!((empty.sale, empty.profit), (None, None));
    }

    #[test]
    fn what_you_paid() {
        let mut w = World::new();
        let e = w.eval(&potion());
        assert_eq!(
            (e.cost_paid, e.uses_paid),
            (e.cost_today, false),
            "no ledger: the same as today"
        );
        // You hold Peacebloom you paid 30 each for (today 40, usually 50).
        w.paid.insert(
            2447,
            Paid {
                each: 30.0,
                units: 5,
            },
        );
        let e = w.eval(&potion());
        assert_eq!(
            (e.parts[0].paid, e.parts[0].paid_units),
            (Some(30.0), Some(5))
        );
        assert_eq!(e.cost_paid, Some(110.0), "30 + 2x30 + 20");
        assert_eq!(
            (e.now_paid, e.now),
            (Some(80.0), Some(70.0)),
            "190 - 110, and today's stays 190 - 120"
        );
        assert!(e.uses_paid);
        assert_eq!(e.cost_today, Some(120.0), "today's cost doesn't change");
    }

    #[test]
    fn queue_with_what_you_paid() {
        let mut w = World::new();
        w.paid.insert(
            2447,
            Paid {
                each: 30.0,
                units: 4,
            },
        );
        let char = CharRecipes {
            profs: HashMap::from([(
                "Alchemy".into(),
                ProfRecipes {
                    list: HashMap::from([
                        (1, potion()),
                        (2, recipe("Loser", Some(1000), &[(2447, 2)])),
                    ]),
                    ..ProfRecipes::default()
                },
            )]),
            ..CharRecipes::default()
        };
        let q = |id, n| QueueEntry {
            id,
            prof: "Alchemy".into(),
            n,
        };
        let have = HashMap::from([(2447, 4), (3371, 10)]);
        let v = queue(&[q(1, 3), q(2, 1)], Some(&char), &w.prices(), &have);
        assert_eq!(v.reagents[0].paid, Some(30.0));
        // Peacebloom: 4 from the bags at 30, 1 bought at 40 = 160 instead of 200; the rest as before (440)
        assert_eq!(v.all_cost_paid, Some(400.0));
        assert_eq!((v.profit, v.profit_paid), (Some(177.5), Some(217.5)));
    }

    #[test]
    fn a_characters_stock_and_buys_give_the_paid_price() {
        use crate::saved::{CharRec, LedgerEntry, MidasDb};
        let buy = |t, qty, total| LedgerEntry {
            t,
            kind: "buy".into(),
            id: Some(2447),
            qty: Some(qty),
            total: Some(total),
            ..LedgerEntry::default()
        };
        let mut db = MidasDb::default();
        // 3 in the bags and 2 in the bank; bought 10 at 20 long ago, then 4 at 35
        let rec = CharRec {
            name: "Goldie".into(),
            bags: HashMap::from([(2447, 3)]),
            bank: HashMap::from([(2447, 2)]),
            ..CharRec::default()
        };
        db.chars.insert("G1".into(), rec);
        db.ledger
            .insert("G1".into(), vec![buy(100, 10, 200), buy(200, 4, 140)]);
        let data = Data::from_saved(vec![db], NOW);
        let p = prices_for(&data, "G1", NOW);
        // the 5 held are the newest 4 (35) and 1 of the older (20): 160 / 5 = 32
        assert_eq!(
            p.paid[&2447],
            Paid {
                each: 32.0,
                units: 5
            }
        );
        assert!(prices_for(&data, "nobody", NOW).paid.is_empty());
    }

    #[test]
    fn money_text() {
        assert_eq!(money(12345.4), "1g 23s 45c");
        assert_eq!(money(5.0), "5c");
        assert_eq!(money(100.0), "1s 0c");
    }
}
