//! Price logic: a port of the functions at the top of `tools/portal.py`, which themselves mirror
//! `ns.MarketValue` and `ns.Trend` in `Midas/Prices.lua`. Keep all three in step.
//!
//! Money is in copper (1g = 100s = 10000c) and stored as `f64` (a 64-bit floating-point number),
//! because market values are averages and can have fractions. Times are Unix seconds as `i64`
//! (a signed 64-bit integer), the same numbers the game writes with `time()`.

/// Two price samples must be at least this far apart (6 hours, in seconds) before a trend is shown.
/// `const` is a value fixed at compile time; by convention its name is in UPPER_CASE.
pub const SAMPLE_GAP: i64 = 6 * 3600;

/// The window the portal uses for its "7-day change" column.
pub const TREND_DAYS: i64 = 7;

/// The middle value of `values`, or the average of the two middle ones when the count is even.
/// Returns `None` for an empty list.
///
/// `&[f64]` is a *slice*: a borrowed view of some `f64`s that live somewhere else (a `Vec`, an
/// array...). Borrowing (`&`) means this function can read them but does not take ownership,
/// so the caller still has its list afterwards.
///
/// `Option<f64>` is Rust's "maybe a value": either `Some(x)` or `None`. Rust has no `null`;
/// the type itself says a value can be missing, and the compiler makes callers handle that case.
pub fn median(values: &[f64]) -> Option<f64> {
    if values.is_empty() {
        return None;
    }
    // We need to sort, but we only borrowed `values`, so we can't reorder them in place.
    // `.to_vec()` makes our own copy (a `Vec<f64>`, a growable list we own).
    // `mut` marks the variable as changeable: variables are read-only unless you say otherwise.
    let mut sorted = values.to_vec();
    // Floats don't have a total order (NaN is not smaller or larger than anything), so `sort()`
    // isn't available on them. `total_cmp` defines an order for every float, NaN included.
    sorted.sort_by(|a, b| a.total_cmp(b));

    let n = sorted.len();
    let mid = if n % 2 == 1 {
        sorted[n / 2]
    } else {
        (sorted[n / 2 - 1] + sorted[n / 2]) / 2.0
    };
    // The last expression in a function, written without a semicolon, is its return value.
    Some(mid)
}

/// Market value looks at the week before an item's newest sample (`ns.MV_WINDOW`): 14 samples 6 hours apart can
/// reach back weeks, and a price that crashed kept its old value for days.
pub const MV_WINDOW: i64 = 7 * 86400;
/// With fewer recent samples than this, the newest this many are used instead.
pub const MV_MIN_RECENT: usize = 3;

/// The samples market value is taken from (`ns.RecentSamples`, `recent_samples` in portal.py): those within
/// [`MV_WINDOW`] of the newest sample's time, or the newest [`MV_MIN_RECENT`] when fewer are. `times[i]` is
/// the time of `samples[i]`; a `None` counts as old, and with no times at all every sample is used.
pub fn recent_samples(samples: &[f64], times: &[Option<i64>]) -> Vec<f64> {
    // `.flatten()` on an iterator of `Option`s skips the `None`s and unwraps the rest.
    let Some(newest) = times.iter().take(samples.len()).flatten().max().copied() else {
        return samples.to_vec();
    };
    let keep: Vec<f64> = samples
        .iter()
        .zip(times)
        .filter(|(_, t)| matches!(t, Some(t) if *t >= newest - MV_WINDOW))
        .map(|(&v, _)| v)
        .collect();
    if keep.len() >= MV_MIN_RECENT {
        keep
    } else {
        samples[samples.len().saturating_sub(MV_MIN_RECENT)..].to_vec()
    }
}

/// The average of the samples within a factor of two of their median (`ns.MarketValue`).
/// With fewer than three samples it is the plain average. `None` when there are no samples.
pub fn market_value(samples: &[f64]) -> Option<f64> {
    if samples.is_empty() {
        return None;
    }
    if samples.len() < 3 {
        return Some(average(samples));
    }
    // The `?` operator: if `median` returns `None`, return `None` from this function right here;
    // otherwise unwrap the `Some` and carry on with the value. (It can't be `None` at this point,
    // because the list isn't empty, but `?` is shorter and safer than assuming that.)
    let med = median(samples)?;

    // An *iterator chain*: walk the samples, keep the ones inside [med/2, med*2], and copy each kept
    // number into a new `Vec`. `|&x| ...` is a *closure* (an inline function); the `&` in `&x`
    // unpacks the reference the iterator hands us, so `x` is a plain `f64`.
    let keep: Vec<f64> = samples
        .iter()
        .copied()
        .filter(|&x| med / 2.0 <= x && x <= med * 2.0)
        .collect();

    if keep.is_empty() {
        Some(med)
    } else {
        Some(average(&keep))
    }
}

/// The arithmetic mean. Private (no `pub`): only this module uses it.
fn average(values: &[f64]) -> f64 {
    values.iter().sum::<f64>() / values.len() as f64
}

/// The faction part of an auction-house key: `"6933|1|Alliance"` -> `"Alliance"`. Also copes with
/// older key formats such as `"Stormwind City|Alliance"` and `"-Alliance"`.
///
/// The result is a `&str` (a borrowed piece of text) that points *into* `key`: no new string is
/// made. The compiler checks that the result is never used after `key` is gone. This tracking is
/// called a *lifetime*; here Rust works it out on its own because there is only one input.
pub fn ah_label(key: &str) -> &str {
    // `rsplit` splits from the right, so `.next()` is the last piece.
    // `unwrap_or` says what to use if there was no piece at all.
    let last = key.rsplit(['|', '-']).next().unwrap_or("");
    if last.is_empty() {
        key
    } else {
        last
    }
}

/// One price point for an item: when it was seen and its lowest unit price.
///
/// A `struct` groups named fields into a new type. The `#[derive(...)]` line asks the compiler to
/// write some standard behaviour for us: `Debug` lets us print it with `{:?}`, `Clone`/`Copy`
/// let us duplicate it freely (it is just two numbers), `PartialEq` lets tests compare with `==`.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct PricePoint {
    pub time: i64,
    pub price: f64,
}

/// Percent change of `current` against the oldest point inside the last `days` days.
///
/// `points` must be sorted oldest first. Returns `None` unless the oldest point in the window is
/// at least [`SAMPLE_GAP`] older than the newest point overall (the same rule as `ns.Trend`).
/// Points with a price of zero are ignored, as Python ignores "falsy" prices.
pub fn trend(points: &[PricePoint], current: Option<f64>, now: i64, days: i64) -> Option<f64> {
    let current = current?; // no current price -> no trend. (This new `current` *shadows* the old one.)
    if points.len() < 2 {
        return None;
    }
    let window = days * 86400;
    // `find` stops at the first match, which is the oldest point because the list is sorted.
    let first = points
        .iter()
        .find(|p| now - p.time <= window && p.price > 0.0)?;
    // Python also needs two points inside the window; count them without building a new list.
    let inside = points
        .iter()
        .filter(|p| now - p.time <= window && p.price > 0.0)
        .count();
    if inside < 2 {
        return None;
    }
    // `last()` gives `Option<&PricePoint>`; we already know the list has at least two points.
    let last = points.last()?;
    if last.time - first.time < SAMPLE_GAP {
        return None;
    }
    Some((current / first.price - 1.0) * 100.0)
}

// ------------------------------------------------------------------------------------------------
// Tests: ported from `tests/test_portal.py`. Run them with `cargo test`.
//
// `#[cfg(test)]` means "only compile this module when running tests", so it adds nothing to the
// real program. Each `#[test]` function is one test; it passes unless it panics (crashes), and
// `assert_eq!(left, right)` panics with both values printed when they differ.
// ------------------------------------------------------------------------------------------------
#[cfg(test)]
mod tests {
    // `super` is the parent module (this file), `*` brings in everything from it.
    use super::*;

    // A small helper so the tests below read like the Python ones: pt(time, price).
    fn pt(time: i64, price: f64) -> PricePoint {
        PricePoint { time, price }
    }

    #[test]
    fn median_odd_even_empty() {
        assert_eq!(median(&[]), None);
        assert_eq!(median(&[3.0, 1.0, 2.0]), Some(2.0));
        assert_eq!(median(&[4.0, 1.0, 3.0, 2.0]), Some(2.5));
    }

    #[test]
    fn market_value_matches_python() {
        assert_eq!(market_value(&[]), None, "mv empty");
        assert_eq!(market_value(&[100.0, 300.0]), Some(200.0), "mv two");
        // 1000 is more than twice the median (105), so it is dropped: (100 + 110 + 90) / 3 = 100
        assert_eq!(
            market_value(&[100.0, 110.0, 90.0, 1000.0]),
            Some(100.0),
            "mv outlier"
        );
    }

    /// The same cases as tests/test_search.lua and test_portal.py.
    #[test]
    fn market_value_looks_at_the_last_week() {
        const D: f64 = 86400.0;
        let h = [
            7712.0, 7375.0, 7232.0, 6015.0, 4698.0, 7097.0, 5500.0, 8999.0, 195.0, 1500.0, 1000.0,
            45.0, 45.0, 40.0,
        ];
        let days = [
            1.0, 2.0, 2.3, 4.0, 5.0, 6.0, 7.0, 9.0, 13.0, 15.0, 15.2, 16.0, 16.3, 17.0,
        ];
        let t: Vec<Option<i64>> = days.iter().map(|d| Some((d * D) as i64)).collect();
        assert_eq!(
            recent_samples(&h, &t).len(),
            6,
            "the week before the newest"
        );
        assert_eq!(
            market_value(&recent_samples(&h, &t)),
            Some(195.0),
            "a crash"
        );
        assert_eq!(
            recent_samples(&h, &[]),
            h.to_vec(),
            "no times: every sample"
        );
        let d = |n: i64| Some(n * 86400);
        assert_eq!(
            recent_samples(&[10.0, 20.0, 30.0, 40.0], &[d(1), d(2), d(3), d(30)]),
            vec![20.0, 30.0, 40.0],
            "fewer than 3 in the week: the newest 3"
        );
        assert_eq!(
            recent_samples(&[10.0, 20.0, 30.0, 40.0], &[None, None, None, d(30)]),
            vec![20.0, 30.0, 40.0],
            "no time counts as old"
        );
        assert_eq!(
            recent_samples(&[1.0, 2.0, 3.0, 4.0], &[d(0), d(7), d(8), d(14)]),
            vec![2.0, 3.0, 4.0],
            "the edge of the window counts"
        );
    }

    #[test]
    fn ah_labels_including_legacy_keys() {
        assert_eq!(ah_label("6933|1|Alliance"), "Alliance");
        assert_eq!(ah_label("Stormwind City|Alliance"), "Alliance");
        assert_eq!(ah_label("-Alliance"), "Alliance");
        assert_eq!(ah_label("Neutral"), "Neutral");
        assert_eq!(ah_label(""), "");
    }

    #[test]
    fn trend_needs_two_points_six_hours_apart() {
        let now = 1_000_000; // Rust allows `_` in numbers for readability, like Python
        assert_eq!(
            trend(
                &[pt(now - 3600, 100.0), pt(now, 90.0)],
                Some(90.0),
                now,
                TREND_DAYS
            ),
            None,
            "trend too close"
        );
    }

    #[test]
    fn trend_down_ten_percent() {
        let now = 1_000_000;
        let t = trend(
            &[pt(now - 86400, 100.0), pt(now, 90.0)],
            Some(90.0),
            now,
            TREND_DAYS,
        );
        // Floats rarely come out exact, so round before comparing (the Python test does the same).
        assert_eq!(t.map(f64::round), Some(-10.0));
    }

    #[test]
    fn trend_ignores_points_outside_the_window() {
        let now = 1_000_000;
        let points = [
            pt(now - 30 * 86400, 100.0),
            pt(now - 3600, 95.0),
            pt(now, 90.0),
        ];
        assert_eq!(trend(&points, Some(90.0), now, TREND_DAYS), None);
    }

    #[test]
    fn trend_without_current_price() {
        let now = 1_000_000;
        assert_eq!(
            trend(
                &[pt(now - 86400, 100.0), pt(now, 90.0)],
                None,
                now,
                TREND_DAYS
            ),
            None
        );
    }
}
