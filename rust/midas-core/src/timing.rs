//! Best day to buy and sell (#24): each item's typical price by weekday and around the weekly reset, from its
//! price history (every archived scan plus the addon's samples).
//!
//! An item's price drifts over weeks, and that drift would swamp a weekly pattern. So each point is first
//! compared with the item's *usual price at the time*: the median of its points within 3½ days either side.
//! A ratio of 0.9 means "10% below what it cost that week". The ratios are then grouped by weekday, and each
//! weekday's median says how cheap or dear that day tends to be.
//!
//! Weekdays are in the player's own time zone, which only the page knows: it passes its offset from UTC.

use serde::Serialize;

use crate::prices::PricePoint;

pub const DAY: i64 = 86400;
pub const WEEK: i64 = 7 * DAY;
/// The weekly reset on US realms: Tuesday 15:00 UTC (`WTF/Config.wtf` says `portal "US"`). 6 January 1970 was
/// a Tuesday, so this is the first reset after Unix time 0.
pub const RESET: i64 = 5 * DAY + 15 * 3600;
/// Points within this much either side make the "usual price at the time".
pub const WINDOW: i64 = 3 * DAY + DAY / 2;
/// The least history to call a pattern: two weeks, ten points, and a day seen in two different weeks to name it.
pub const MIN_SPAN_DAYS: f64 = 14.0;
pub const MIN_POINTS: usize = 10;
pub const MIN_WEEKS: usize = 2;
/// An item whose usual price moved more than this many times over its history is trending (rising or
/// crashing), and a trend that steep hides any weekly pattern.
pub const MAX_DRIFT: f64 = 2.0;

pub const DAY_NAMES: [&str; 7] = [
    "Sunday",
    "Monday",
    "Tuesday",
    "Wednesday",
    "Thursday",
    "Friday",
    "Saturday",
];

/// One weekday: how many points fell on it, and the median of their ratios.
#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct Day {
    /// 0 = Sunday ... 6 = Saturday, like JavaScript's `getDay()`.
    pub day: u8,
    pub n: usize,
    /// How many different weeks had points on this day.
    pub weeks: usize,
    /// The median over those weeks of each week's median ratio (so one busy week can't outvote the rest).
    pub ratio: Option<f64>,
}

#[derive(Debug, Clone, Serialize, PartialEq)]
pub struct Week {
    pub days: Vec<Day>,
    /// Median ratio in the 24 hours after the weekly reset, and in the rest of the week.
    pub after_reset: Option<f64>,
    pub rest_of_week: Option<f64>,
    pub points: usize,
    pub span_days: f64,
    /// Enough history to name a cheapest and dearest day.
    pub enough: bool,
    pub cheapest: Option<u8>,
    pub dearest: Option<u8>,
    /// How much dearer the dearest day is than the cheapest, as a share (0.12 = 12%).
    pub swing: Option<f64>,
    /// Weeks that had both the cheapest and the dearest day, all of them in that order.
    pub held_weeks: usize,
    /// False when the usual price moved more than [`MAX_DRIFT`] times: a trend, too steep to see a week in.
    pub steady: bool,
}

/// The median of some numbers (`None` for none). Sorts its input.
pub fn median(xs: &mut [f64]) -> Option<f64> {
    if xs.is_empty() {
        return None;
    }
    // `total_cmp` orders every f64, NaN included, so sorting can't panic.
    xs.sort_by(f64::total_cmp);
    let m = xs.len() / 2;
    Some(if xs.len() % 2 == 1 {
        xs[m]
    } else {
        (xs[m - 1] + xs[m]) / 2.0
    })
}

/// The weekday (0 = Sunday) of a Unix time, `offset` seconds east of UTC.
pub fn weekday(t: i64, offset: i64) -> u8 {
    // 1 January 1970 was a Thursday (4). `div_euclid` / `rem_euclid` round towards minus infinity, so times
    // before 1970 (or a negative offset at midnight) still land on the right day.
    ((t + offset).div_euclid(DAY) + 4).rem_euclid(7) as u8
}

/// Within 24 hours after a weekly reset?
pub fn after_reset(t: i64) -> bool {
    (t - RESET).rem_euclid(WEEK) < DAY
}

/// Each point's time, its price over the median of the points within [`WINDOW`] of it, and that median (the
/// "usual price"). A point counts only with scans on both sides of it in the window: at the edges of the
/// history, or next to a long gap, the median would lean on one side of any trend. In time order.
pub fn ratios(points: &[PricePoint]) -> Vec<(i64, f64, f64)> {
    let mut out = Vec::with_capacity(points.len());
    let (mut lo, mut hi) = (0, 0);
    for p in points {
        // A sliding window: both ends only move forward, so this stays fast on long histories.
        while points[lo].time < p.time - WINDOW {
            lo += 1;
        }
        while hi < points.len() && points[hi].time <= p.time + WINDOW {
            hi += 1;
        }
        let both_sides = points[lo].time < p.time && points[hi - 1].time > p.time;
        if !both_sides {
            continue;
        }
        let mut around: Vec<f64> = points[lo..hi].iter().map(|q| q.price).collect();
        if let Some(usual) = median(&mut around).filter(|&u| u > 0.0) {
            out.push((p.time, p.price / usual, usual));
        }
    }
    out
}

/// Which week (counted from a Sunday midnight, local time) a time falls in.
fn week_number(t: i64, offset: i64) -> i64 {
    // 4 January 1970 (3 days after Unix time 0) was a Sunday.
    (t + offset - 3 * DAY).div_euclid(WEEK)
}

/// An item's week. A day only counts once it was seen in [`MIN_WEEKS`] different weeks, and a cheapest and
/// dearest day are named only when *every* week that had both agrees which is cheaper: a pattern, not one
/// odd listing.
pub fn week(points: &[PricePoint], offset: i64) -> Week {
    use std::collections::BTreeMap;
    let rs = ratios(points);
    // (day, week number) -> that day's ratios in that week. A BTreeMap keeps the weeks in order.
    let mut cells: BTreeMap<(u8, i64), Vec<f64>> = BTreeMap::new();
    let (mut reset, mut rest) = (Vec::new(), Vec::new());
    for &(t, r, _) in &rs {
        cells
            .entry((weekday(t, offset), week_number(t, offset)))
            .or_default()
            .push(r);
        if after_reset(t) {
            reset.push(r)
        } else {
            rest.push(r)
        }
    }
    // Each cell's median: one number per day per week.
    let per_week: BTreeMap<(u8, i64), f64> = cells
        .iter_mut()
        .filter_map(|(&k, rs)| median(rs).map(|m| (k, m)))
        .collect();
    let days: Vec<Day> = (0..7u8)
        .map(|day| {
            // `range` on a BTreeMap with tuple keys: every entry whose first part is `day`.
            let in_day = (day, i64::MIN)..=(day, i64::MAX);
            let mut ms: Vec<f64> = per_week.range(in_day.clone()).map(|(_, &m)| m).collect();
            let n = cells.range(in_day).map(|(_, v)| v.len()).sum();
            Day {
                day,
                n,
                weeks: ms.len(),
                ratio: median(&mut ms),
            }
        })
        .collect();
    let span_days = match (points.first(), points.last()) {
        (Some(a), Some(b)) => (b.time - a.time) as f64 / DAY as f64,
        _ => 0.0,
    };
    let named: Vec<&Day> = days
        .iter()
        .filter(|d| d.weeks >= MIN_WEEKS && d.ratio.is_some())
        .collect();
    let long_enough = span_days >= MIN_SPAN_DAYS && rs.len() >= MIN_POINTS && named.len() >= 2;
    let ratio = |d: &Day| d.ratio.unwrap_or(1.0);
    // `min_by` needs a comparison; `total_cmp` again, as f64 has no plain `Ord`.
    let cheapest = named
        .iter()
        .copied()
        .min_by(|a, b| ratio(a).total_cmp(&ratio(b)));
    let dearest = named
        .iter()
        .copied()
        .max_by(|a, b| ratio(a).total_cmp(&ratio(b)));
    // Did it hold every week that had both days?
    let (mut held, mut broke) = (0, 0);
    if let (Some(c), Some(d)) = (cheapest, dearest) {
        for (&(day, wk), &mc) in &per_week {
            if day != c.day {
                continue;
            }
            if let Some(&md) = per_week.get(&(d.day, wk)) {
                if md > mc {
                    held += 1
                } else {
                    broke += 1
                }
            }
        }
    }
    let usual = rs.iter().map(|&(_, _, u)| u);
    let (low, high) = usual.fold((f64::MAX, 0.0_f64), |(lo, hi), u| (lo.min(u), hi.max(u)));
    let steady = rs.is_empty() || high / low <= MAX_DRIFT;
    let enough = long_enough && steady && held >= MIN_WEEKS && broke == 0;
    let swing = match (cheapest, dearest) {
        (Some(c), Some(d)) if enough => Some(ratio(d) / ratio(c) - 1.0),
        _ => None,
    };
    Week {
        after_reset: median(&mut reset),
        rest_of_week: median(&mut rest),
        points: rs.len(),
        span_days,
        enough,
        cheapest: cheapest.filter(|_| enough).map(|d| d.day),
        dearest: dearest.filter(|_| enough).map(|d| d.day),
        swing,
        held_weeks: held,
        steady,
        days,
    }
}

/// The whole market's week: for each weekday, the median over items of the item's own ratio that day. Every
/// item with two weeks of history counts, pattern or not (only those with a pattern would skew it). `n` is
/// how many items had that day; `weeks` the most weeks any of them had it.
pub fn market(weeks: &[&Week]) -> Vec<Day> {
    let long: Vec<&&Week> = weeks
        .iter()
        .filter(|w| w.span_days >= MIN_SPAN_DAYS)
        .collect();
    (0..7)
        .map(|day| {
            let mut rs: Vec<f64> = long
                .iter()
                .filter(|w| w.days[day].weeks >= MIN_WEEKS)
                .filter_map(|w| w.days[day].ratio)
                .collect();
            let weeks = long.iter().map(|w| w.days[day].weeks).max().unwrap_or(0);
            Day {
                day: day as u8,
                n: rs.len(),
                weeks,
                ratio: median(&mut rs),
            }
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    const H: i64 = 3600;

    /// Two points a day for `weeks` weeks from a Sunday midnight UTC, at `base` copper with each weekday's
    /// factor from `by_day` (Sunday first), and the price rising by half over the whole time.
    fn history(weeks: i64, base: f64, by_day: [f64; 7]) -> Vec<PricePoint> {
        history_drift(weeks, base, by_day, 0.5)
    }

    fn history_drift(weeks: i64, base: f64, by_day: [f64; 7], drift: f64) -> Vec<PricePoint> {
        let start = 3 * DAY; // 4 January 1970, a Sunday
        let total = weeks * WEEK;
        (0..weeks * 14)
            .map(|i| {
                let time = start + i * 12 * H + 2 * H;
                let drift = 1.0 + drift * (time - start) as f64 / total as f64;
                PricePoint {
                    time,
                    price: base * drift * by_day[weekday(time, 0) as usize],
                }
            })
            .collect()
    }

    #[test]
    fn weekdays_and_resets() {
        assert_eq!(weekday(0, 0), 4, "1 January 1970 was a Thursday");
        assert_eq!(weekday(3 * DAY, 0), 0, "4 January was a Sunday");
        assert_eq!(
            weekday(3 * DAY, -H),
            6,
            "an hour west of UTC it's still Saturday"
        );
        assert_eq!(weekday(-1, 0), 3, "a second before 1970: Wednesday");
        assert!(after_reset(RESET) && after_reset(RESET + 23 * H) && !after_reset(RESET + 25 * H));
        assert!(after_reset(RESET + 10 * WEEK + H), "every week");
        assert_eq!(weekday(RESET, 0), 2, "the reset is on a Tuesday");
    }

    #[test]
    fn medians() {
        assert_eq!(median(&mut []), None);
        assert_eq!(median(&mut [3.0, 1.0, 2.0]), Some(2.0));
        assert_eq!(median(&mut [4.0, 1.0, 2.0, 3.0]), Some(2.5));
    }

    #[test]
    fn finds_the_cheap_and_dear_days_despite_drift() {
        // Cheap on Tuesday (reset day), dear on Saturday, while the price rises by half over three weeks.
        let w = week(&history(3, 1000.0, [1.0, 1.0, 0.8, 1.0, 1.0, 1.0, 1.25]), 0);
        assert!(w.enough, "{w:?}");
        assert_eq!((w.cheapest, w.dearest), (Some(2), Some(6)));
        // The true swing is 1.25 / 0.8 - 1 = 56%. The estimate runs high: near the start and end of the history
        // the window is cut short, so the "usual price" there leans on one side of the drift. Good enough to
        // name the days and rank items, not to quote as an exact percentage.
        let swing = w.swing.unwrap();
        assert!((0.45..0.75).contains(&swing), "{swing}");
        assert!(
            w.after_reset.unwrap() < w.rest_of_week.unwrap(),
            "cheaper after the reset"
        );
    }

    #[test]
    fn a_flat_price_has_no_swing() {
        // Only the slow rise is left, and comparing with the usual price at the time removes it.
        let w = week(&history(3, 500.0, [1.0; 7]), 0);
        assert!(w.swing.is_none_or(|s| s < 0.05), "{w:?}");
        for d in &w.days {
            assert!((d.ratio.unwrap() - 1.0).abs() < 0.05, "{d:?}");
        }
    }

    #[test]
    fn a_crash_is_not_a_week() {
        // The price falls to a tenth over three weeks, cheapest on Tuesdays: too steep to call a pattern.
        let w = week(
            &history_drift(3, 1000.0, [1.0, 1.0, 0.8, 1.0, 1.0, 1.0, 1.25], -0.9),
            0,
        );
        assert!(!w.steady && !w.enough && w.cheapest.is_none(), "{w:?}");
    }

    #[test]
    fn edge_points_are_skipped() {
        let pts = history(3, 1000.0, [1.0; 7]);
        let rs = ratios(&pts);
        assert_eq!(
            rs.len(),
            pts.len() - 2,
            "the first and last point have scans on one side only"
        );
    }

    #[test]
    fn too_little_history_names_no_day() {
        let w = week(&history(1, 1000.0, [1.0, 1.0, 0.8, 1.0, 1.0, 1.0, 1.25]), 0);
        assert!(!w.enough && w.cheapest.is_none() && w.swing.is_none());
        assert_eq!(
            w.days.iter().map(|d| d.n).sum::<usize>(),
            12,
            "but the days are still counted (all 14 points but the first and last)"
        );
        assert!(week(&[], 0).days.iter().all(|d| d.ratio.is_none()));
    }

    #[test]
    fn the_time_zone_moves_points_between_days() {
        // One point a day at 02:00 UTC for three weeks: five hours west of UTC each is on the day before.
        let pts: Vec<PricePoint> = (0..21)
            .map(|i| PricePoint {
                time: 3 * DAY + i * DAY + 2 * H,
                price: 1000.0,
            })
            .collect();
        assert_eq!(
            (weekday(pts[1].time, 0), weekday(pts[1].time, -5 * H)),
            (1, 0),
            "Monday 02:00 is Sunday 21:00"
        );
        let utc = week(&pts, 0);
        let west = week(&pts, -5 * H);
        for d in 0..7 {
            assert_eq!(west.days[d].n, utc.days[(d + 1) % 7].n, "day {d}");
        }
    }

    #[test]
    fn one_odd_week_is_not_a_pattern() {
        // Tuesday is cheap in week one and dear in week two: no steady pattern, so no days are named.
        let mut pts = history_drift(1, 1000.0, [1.0, 1.0, 0.7, 1.0, 1.0, 1.0, 1.0], 0.0);
        for (k, by_day) in [(1, [1.0, 1.0, 1.4, 1.0, 1.0, 1.0, 1.0]), (2, [1.0; 7])] {
            let mut more = history_drift(1, 1000.0, by_day, 0.0);
            for p in &mut more {
                p.time += k * WEEK;
            }
            pts.extend(more);
        }
        let w = week(&pts, 0);
        assert!(!w.enough && w.cheapest.is_none(), "{w:?}");
        assert_eq!(w.days[2].weeks, 3);
    }

    /// Weeks stitched together, each flat apart from its own weekday factors.
    fn weeks_of(factors: &[[f64; 7]]) -> Vec<PricePoint> {
        let mut pts = Vec::new();
        for (k, by_day) in factors.iter().enumerate() {
            let mut more = history_drift(1, 1000.0, *by_day, 0.0);
            for p in &mut more {
                p.time += k as i64 * WEEK;
            }
            pts.extend(more);
        }
        pts
    }

    #[test]
    fn a_day_order_must_hold_every_week() {
        // Monday is cheapest and Saturday dearest overall, but in week two Monday was dearer than Saturday.
        let mon_cheap = [1.0, 0.7, 1.0, 1.0, 1.0, 1.0, 1.2];
        let mon_dear = [1.0, 1.3, 1.0, 1.0, 1.0, 1.0, 1.2];
        let w = week(&weeks_of(&[mon_cheap, mon_dear, mon_cheap]), 0);
        assert_eq!(w.held_weeks, 2);
        assert!(
            !w.enough && w.cheapest.is_none(),
            "one week the other way round: {w:?}"
        );
        let w = week(&weeks_of(&[mon_cheap, mon_cheap, mon_cheap]), 0);
        assert!(
            w.enough && w.cheapest == Some(1) && w.dearest == Some(6),
            "{w:?}"
        );
    }

    #[test]
    fn a_steep_trend_hides_the_week() {
        // The same clean weekly pattern each week, but each week at a third of the week before.
        let pattern = [1.0, 0.7, 1.0, 1.0, 1.0, 1.0, 1.2];
        let mut pts = weeks_of(&[pattern, pattern, pattern]);
        for p in &mut pts {
            let k = (p.time - 3 * DAY).div_euclid(WEEK);
            p.price /= 3f64.powi(k as i32);
        }
        let w = week(&pts, 0);
        assert!(!w.steady && !w.enough, "{w:?}");
    }

    #[test]
    fn market_takes_the_median_item() {
        let a = week(&history(3, 1000.0, [1.0, 1.0, 0.8, 1.0, 1.0, 1.0, 1.25]), 0);
        let b = week(&history(3, 300.0, [1.0, 1.0, 0.9, 1.0, 1.0, 1.0, 1.1]), 0);
        let c = week(&history(1, 300.0, [1.0, 1.0, 0.1, 1.0, 1.0, 1.0, 1.0]), 0); // not enough: ignored
        let m = market(&[&a, &b, &c]);
        assert_eq!(m[2].n, 2);
        assert!(m[2].ratio.unwrap() < 1.0 && m[6].ratio.unwrap() > 1.0);
    }
}
