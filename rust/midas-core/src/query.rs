//! The Midas query language: what you type in the search box (`herb mv>5g qty>100 g:flasks`).
//! A port of `parse_query` / `match` in `tools/portal.py`, which mirror `Midas/Search.lua`. Keep them in step.
//!
//! A query is space-separated *words*, and an item must match **all** of them:
//! - `peace`         name contains "peace" (a word that is all digits also matches that item ID)
//! - `mv>5g`         a *filter*: field, comparison, value. Fields: `mv`, `min`/`lowest`, `qty`, `age`, `id`, `trend`
//! - `g:flasks`      only items in the group "flasks" (`_` stands for a space)
//! - `t:herb`        item categories: only the game knows them, so they're reported as unsupported and ignored

use std::collections::HashSet;

use serde::Serialize;

use crate::saved::ItemId;

/// One item as the search sees it: the numbers a filter can test.
/// (Built from the saved data by the `data` module; kept here so a query can be tested on its own.)
///
/// `Serialize` lets the desktop app send rows to the page as JSON. The page was written for the Python
/// portal's short keys (`m`, `q`, `t`), so `#[serde(rename)]` gives those names in JSON while the Rust
/// fields keep readable ones.
#[derive(Debug, Clone, PartialEq, Serialize)]
pub struct Row {
    pub id: ItemId,
    pub name: Option<String>,
    /// Lowest unit price in copper (0 if unknown).
    #[serde(rename = "m")]
    pub min: f64,
    /// Market value in copper (0 if unknown).
    pub mv: f64,
    #[serde(rename = "q")]
    pub qty: f64,
    /// When the item was last seen (Unix seconds, 0 if never).
    #[serde(rename = "t")]
    pub seen: i64,
    /// 7-day price change in percent, if there's enough history.
    pub trend: Option<f64>,
}

/// What a filter can look at. A plain enum: each variant is just a name, no data.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Field {
    Mv,
    Min,
    Qty,
    Age,
    Id,
    Trend,
}

/// How a filter compares.
#[derive(Debug, Clone, Copy, PartialEq)]
pub enum Op {
    Gt,
    Lt,
    Ge,
    Le,
    Eq,
}

/// One filter word, like `mv>5g`, already parsed: `Filter { field: Mv, op: Gt, value: 50000.0 }`.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Filter {
    pub field: Field,
    pub op: Op,
    pub value: f64,
}

/// A whole parsed query.
#[derive(Debug, Clone, Default, PartialEq)]
pub struct Query {
    /// Name words (lowercase).
    pub terms: Vec<String>,
    pub filters: Vec<Filter>,
    /// The group from `g:name`, with `_` turned into spaces (lowercase).
    pub group: Option<String>,
    /// Words the portal can't handle (`t:`, `c:`, `s:` categories), as typed.
    pub unsupported: Vec<String>,
}

// `impl Type { ... }` adds *methods*: functions called with a dot, like `field.parse_value("5g")`.
// `&self` means the method borrows the value it's called on.
impl Field {
    /// The field for a name in a filter word. `Option` because most words aren't field names.
    fn from_name(name: &str) -> Option<Field> {
        match name {
            "mv" => Some(Field::Mv),
            "min" | "lowest" => Some(Field::Min), // `|` in a pattern: either one
            "qty" => Some(Field::Qty),
            "age" => Some(Field::Age),
            "id" => Some(Field::Id),
            "trend" => Some(Field::Trend),
            _ => None, // `_` matches anything else
        }
    }

    /// Read a filter value the way this field expects: money for prices, a duration for age.
    fn parse_value(self, text: &str) -> Option<f64> {
        match self {
            Field::Mv | Field::Min => parse_money(text),
            Field::Age => parse_age(text),
            Field::Qty | Field::Id | Field::Trend => text.parse::<f64>().ok(),
        }
    }

    /// This field's value for one row. `None` when the row has no value (only `trend` can be missing).
    pub fn value(self, row: &Row, now: i64) -> Option<f64> {
        match self {
            Field::Mv => Some(row.mv),
            Field::Min => Some(row.min),
            Field::Qty => Some(row.qty),
            Field::Age => Some((now - row.seen) as f64),
            Field::Id => Some(row.id as f64),
            Field::Trend => row.trend,
        }
    }
}

impl Op {
    fn from_symbol(symbol: &str) -> Option<Op> {
        match symbol {
            ">" => Some(Op::Gt),
            "<" => Some(Op::Lt),
            ">=" => Some(Op::Ge),
            "<=" => Some(Op::Le),
            "=" | "==" => Some(Op::Eq),
            _ => None,
        }
    }

    pub fn test(self, left: f64, right: f64) -> bool {
        match self {
            Op::Gt => left > right,
            Op::Lt => left < right,
            Op::Ge => left >= right,
            Op::Le => left <= right,
            Op::Eq => left == right,
        }
    }
}

/// A number followed by an optional unit letter: `5g`, `.5`, `2.5s`. Returns the number and the unit
/// (`None` when there's no letter). Same rule as the Python regex `(\d*\.?\d+)([unit]?)`: digits with at
/// most one dot, ending in a digit, no sign.
fn number_and_unit(text: &str, units: &str) -> Option<(f64, Option<char>)> {
    let (number, unit) = match text.chars().last() {
        Some(c) if units.contains(c) => (&text[..text.len() - c.len_utf8()], Some(c)),
        _ => (text, None),
    };
    let digits_ok = !number.is_empty()
        && number.ends_with(|c: char| c.is_ascii_digit())
        && number.chars().all(|c| c.is_ascii_digit() || c == '.')
        && number.matches('.').count() <= 1;
    if !digits_ok {
        return None;
    }
    // `.ok()?`: parse returns a `Result`; turn it into an `Option` and bail out with `None` on failure.
    Some((number.parse::<f64>().ok()?, unit))
}

/// Money in copper: `5g` = 50000, `50s` = 5000, `30c` = 30. No letter means gold.
pub fn parse_money(text: &str) -> Option<f64> {
    let (n, unit) = number_and_unit(text, "gsc")?;
    Some(
        n * match unit {
            Some('s') => 100.0,
            Some('c') => 1.0,
            _ => 10000.0,
        },
    )
}

/// A duration in seconds: `30m`, `2d`, `6h`. No letter means hours.
pub fn parse_age(text: &str) -> Option<f64> {
    let (n, unit) = number_and_unit(text, "mhd")?;
    Some(
        n * match unit {
            Some('m') => 60.0,
            Some('d') => 86400.0,
            _ => 3600.0,
        },
    )
}

/// Try to read one word as a filter (`mv>5g`). `None` if it isn't one, and then it's treated as a name word.
fn parse_filter(word: &str) -> Option<Filter> {
    // Split the word into three parts: letters, comparison symbols, the rest.
    // `find` gives the byte position of the first character that matches, if any.
    let name_end = word.find(|c: char| !c.is_ascii_lowercase())?;
    let (name, rest) = word.split_at(name_end);
    let op_end = rest
        .find(|c: char| !matches!(c, '<' | '>' | '='))
        .unwrap_or(rest.len());
    let (symbol, value) = rest.split_at(op_end);
    if name.is_empty() || symbol.is_empty() || value.is_empty() {
        return None;
    }
    let field = Field::from_name(name)?;
    let op = Op::from_symbol(symbol)?;
    let value = field.parse_value(value)?;
    Some(Filter { field, op, value })
}

/// Parse what the user typed into a [`Query`]. Never fails: words it can't read become name words.
pub fn parse(text: &str) -> Query {
    let mut q = Query::default();
    for word in text.split_whitespace() {
        let w = word.to_lowercase();
        if let Some(filter) = parse_filter(&w) {
            q.filters.push(filter);
        } else if let Some(group) = w.strip_prefix("g:").or_else(|| w.strip_prefix("group:")) {
            if group.is_empty() {
                q.terms.push(w.clone());
            } else {
                q.group = Some(group.replace('_', " "));
            }
        } else if is_category(&w) {
            q.unsupported.push(word.to_string());
        } else {
            q.terms.push(w);
        }
    }
    q
}

/// `t:herb`, `type:...`, `c:...`, `class:...`, `s:...`, `sub:...` (with something after the colon).
fn is_category(word: &str) -> bool {
    ["t:", "type:", "c:", "class:", "s:", "sub:"]
        .iter()
        .any(|p| word.len() > p.len() && word.starts_with(p))
}

impl Query {
    /// Does `row` match every word of the query? `group` is the set of item IDs in the `g:` group,
    /// if the query names one (the caller looks the group up, since that needs the saved groups).
    pub fn matches(&self, row: &Row, now: i64, group: Option<&HashSet<ItemId>>) -> bool {
        for f in &self.filters {
            match f.field.value(row, now) {
                Some(x) if f.op.test(x, f.value) => {}
                _ => return false, // no value, or the comparison failed
            }
        }
        if let Some(ids) = group {
            if !ids.contains(&row.id) {
                return false;
            }
        }
        let name = row.name.as_deref().unwrap_or("").to_lowercase();
        self.terms.iter().all(|term| {
            name.contains(term.as_str())
                || (term.chars().all(|c| c.is_ascii_digit())
                    && term.parse::<u64>().ok() == Some(u64::from(row.id)))
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const NOW: i64 = 1_000_000;

    // The same two rows as tests/test_portal.py.
    fn rows() -> Vec<Row> {
        vec![
            Row {
                id: 2447,
                name: Some("Peacebloom".into()),
                min: 48000.0,
                mv: 50000.0,
                qty: 300.0,
                seen: NOW - 3600,
                trend: Some(-12.0),
            },
            Row {
                id: 13510,
                name: Some("Flask of the Titans".into()),
                min: 1100000.0,
                mv: 1200000.0,
                qty: 12.0,
                seen: NOW - 3 * 86400,
                trend: None,
            },
        ]
    }

    /// IDs of the rows matching `text` (like `find` in the Python test).
    fn find(text: &str, group: Option<&HashSet<ItemId>>) -> Vec<ItemId> {
        let q = parse(text);
        rows()
            .into_iter()
            .filter(|r| q.matches(r, NOW, group))
            .map(|r| r.id)
            .collect()
    }

    // ---- ported from tests/test_portal.py
    #[test]
    fn name_words() {
        assert_eq!(find("peace", None), vec![2447]);
        assert_eq!(find("flask titans", None), vec![13510]);
        assert_eq!(find("PEACE", None), vec![2447], "case doesn't matter");
    }

    #[test]
    fn id_word() {
        assert_eq!(find("13510", None), vec![13510]);
    }

    #[test]
    fn filters() {
        assert_eq!(find("mv>10g", None), vec![13510]);
        assert_eq!(find("min<5g", None), vec![2447]);
        assert_eq!(find("qty>=300", None), vec![2447]);
        assert_eq!(find("age>2d", None), vec![13510]);
        assert_eq!(
            find("trend<-10", None),
            vec![2447],
            "rows without a trend never match a trend filter"
        );
    }

    #[test]
    fn group_set() {
        let set: HashSet<ItemId> = [13510].into_iter().collect();
        assert_eq!(find("", Some(&set)), vec![13510]);
    }

    #[test]
    fn categories_are_reported() {
        assert_eq!(parse("t:herb peace").unsupported, vec!["t:herb"]);
        assert_eq!(parse("t:herb peace").terms, vec!["peace"]);
    }

    #[test]
    fn group_name_uses_underscores_for_spaces() {
        assert_eq!(parse("g:flask_stuff").group.as_deref(), Some("flask stuff"));
        assert_eq!(parse("group:Herbs").group.as_deref(), Some("herbs"));
    }

    // ---- extra checks of the details
    #[test]
    fn money_units() {
        assert_eq!(parse_money("5g"), Some(50000.0));
        assert_eq!(parse_money("5"), Some(50000.0));
        assert_eq!(parse_money("50s"), Some(5000.0));
        assert_eq!(parse_money("30c"), Some(30.0));
        assert_eq!(parse_money(".5g"), Some(5000.0));
        assert_eq!(parse_money("1.25"), Some(12500.0));
        assert_eq!(parse_money("5."), None, "must end in a digit");
        assert_eq!(parse_money("-5g"), None, "no sign");
        assert_eq!(parse_money("g"), None);
        assert_eq!(parse_money("1.2.3"), None);
    }

    #[test]
    fn age_units() {
        assert_eq!(parse_age("30m"), Some(1800.0));
        assert_eq!(parse_age("2"), Some(7200.0));
        assert_eq!(parse_age("1d"), Some(86400.0));
    }

    #[test]
    fn filter_parts() {
        assert_eq!(
            parse("mv>=5g").filters,
            vec![Filter {
                field: Field::Mv,
                op: Op::Ge,
                value: 50000.0
            }]
        );
        assert_eq!(parse("lowest==50s").filters[0].field, Field::Min);
        assert_eq!(parse("trend<-10").filters[0].value, -10.0);
    }

    #[test]
    fn broken_filters_become_name_words() {
        // Same as Python: if any part doesn't parse, the whole word is searched for in names.
        assert_eq!(parse("mv>abc").terms, vec!["mv>abc"]);
        assert_eq!(parse("mv=>5").terms, vec!["mv=>5"], "=> is not an operator");
        assert_eq!(parse("foo>5").terms, vec!["foo>5"], "unknown field");
        assert_eq!(parse("mv>").terms, vec!["mv>"]);
        assert!(parse("mv>abc").filters.is_empty());
    }

    #[test]
    fn empty_query_matches_everything() {
        assert_eq!(find("", None), vec![2447, 13510]);
        assert_eq!(find("   ", None), vec![2447, 13510]);
    }
}
