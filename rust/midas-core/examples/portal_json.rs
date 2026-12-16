//! Print what the desktop app would send the page, as JSON, so it can be compared with the Python portal.
//! An *example* is a small extra program next to a library (`examples/` folder). Run it with:
//!
//! ```text
//! cargo run -p midas-core --example portal_json -- state
//! cargo run -p midas-core --example portal_json -- search "mv>10g" [ah]
//! cargo run -p midas-core --example portal_json -- item 2447
//! cargo run -p midas-core --example portal_json -- groups [ah]
//! cargo run -p midas-core --example portal_json -- scans
//! cargo run -p midas-core --example portal_json -- logs
//! cargo run -p midas-core --example portal_json -- chars
//! cargo run -p midas-core --example portal_json -- ledger
//! cargo run -p midas-core --example portal_json -- crafting
//! cargo run -p midas-core --example portal_json -- recipes Player-6933-00161842 Cooking
//! cargo run -p midas-core --example portal_json -- holdings [query]
//! ```
//! Reads the same files as the app (WOW_DIR, MIDAS_DB), read-only.

use midas_core::data::ArchiveMode;
use midas_core::portal::{self, Portal};
use midas_core::{archive, saved};

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    let arg = |i: usize| args.get(i).map(String::as_str);
    let mut p = Portal::new(
        saved::wow_dir(),
        archive::default_path(),
        ArchiveMode::ReadOnly,
    );
    let snap = p.current();
    let now = portal::now();
    // `serde_json::to_string` works on anything that implements `Serialize`, whatever the type.
    let json = match arg(0) {
        Some("state") => serde_json::to_string(&snap.state(now)),
        Some("search") => serde_json::to_string(&snap.search(
            arg(1).unwrap_or(""),
            arg(2),
            "name",
            false,
            5000,
            now,
        )),
        Some("item") => {
            let id = arg(1)
                .and_then(|s| s.parse().ok())
                .expect("item needs a numeric ID");
            serde_json::to_string(&snap.item(id, now))
        }
        Some("groups") => serde_json::to_string(&snap.groups(arg(1), now)),
        Some("scans") => serde_json::to_string(&snap.scans()),
        Some("logs") => serde_json::to_string(&snap.logs()),
        Some("chars") => serde_json::to_string(&snap.chars()),
        Some("ledger") => serde_json::to_string(&snap.ledger()),
        // `timing [offset-seconds]`, `week <item id> [offset-seconds]`
        Some("timing") => serde_json::to_string(&snap.timing(
            None,
            arg(1).map_or(0, |o| o.parse().expect("offset")),
            100,
        )),
        Some("week") => serde_json::to_string(
            &snap.item_week(
                arg(1)
                    .expect("week needs an item ID")
                    .parse()
                    .expect("item ID"),
                arg(2).map_or(0, |o| o.parse().expect("offset")),
            ),
        ),
        Some("crafting") => serde_json::to_string(&snap.crafting()),
        Some("recipes") => serde_json::to_string(&snap.recipes(
            arg(1).expect("recipes needs a character GUID"),
            arg(2),
            false,
            "now",
            true,
            now as i64,
        )),
        Some("queue") => serde_json::to_string(
            &snap.craft_queue(arg(1).expect("queue needs a character GUID"), now as i64),
        ),
        Some("holdings") => serde_json::to_string(&snap.holdings(arg(1).unwrap_or(""), 100)),
        _ => {
            eprintln!("usage: portal_json state | search <query> [ah] | item <id> | groups [ah] | scans | logs | chars | holdings [query] | ledger | crafting | recipes <guid> [prof] | queue <guid>");
            std::process::exit(2);
        }
    };
    println!("{}", json.expect("serialize"));
}
