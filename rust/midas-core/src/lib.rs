//! Midas core: the logic shared by the command-line tool and (later) the desktop app.
//!
//! This is a *library crate*: it has no `main` function, other crates call into it.
//! It is a port of the Python reference in `tools/portal.py`; results must match it.
//!
//! Modules so far:
//! - [`prices`]: market value, trend and AH labels (mirrors `Midas/Prices.lua`)
//! - [`saved`]: loading `SavedVariables/Midas.lua` into typed structs

// `pub mod prices;` tells the compiler "there is a module called `prices`, its code is in
// `src/prices.rs`, and other crates may use it" (`pub` = public; everything is private by default).
pub mod prices;
pub mod saved;
