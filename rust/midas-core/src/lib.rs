//! Midas core: the logic shared by the command-line tool and (later) the desktop app.
//!
//! This is a *library crate*: it has no `main` function, other crates call into it.
//! It is a port of the Python reference in `tools/portal.py`; results must match it.
//!
//! Modules so far:
//! - [`prices`]: market value, trend and AH labels (mirrors `Midas/Prices.lua`)
//! - [`saved`]: loading `SavedVariables/Midas.lua` into typed structs
//! - [`query`]: the search language (`herb mv>5g g:flasks`)
//! - [`data`]: searchable rows per item, price history, and the search itself
//! - [`archive`]: the scan archive `midas.sqlite` (read history, add new scans)
//! - [`portal`]: what the portal page asks for (item details, groups, scans, logs), ready to send as JSON
//! - [`ledger`]: the ledger (buys, posts, sales) archived in SQLite, and money in and out per item
//! - [`chars`]: the character pages (gold, item value, "where is my item?") from `MidasDB.chars`

// `pub mod prices;` tells the compiler "there is a module called `prices`, its code is in
// `src/prices.rs`, and other crates may use it" (`pub` = public; everything is private by default).
pub mod archive;
pub mod chars;
pub mod crafting;
pub mod data;
pub mod ledger;
pub mod portal;
pub mod prices;
pub mod query;
pub mod saved;
pub mod sync;
pub mod timing;
