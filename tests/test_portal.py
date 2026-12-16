#!/usr/bin/env python3
"""Run with: python3 tests/test_portal.py   (from the repo root). Checks the portal's port of the Lua logic."""
import os, sys
sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "tools"))
import portal as P

passed = failed = 0
def check(name, cond):
    global passed, failed
    if cond: passed += 1
    else: failed += 1; print("FAIL: " + name)

# market value: same rule as ns.MarketValue (outliers beyond 2x the median are dropped)
check("mv empty", P.market_value([]) is None)
check("mv two", P.market_value([100, 300]) == 200)
check("mv outlier", P.market_value([100, 110, 90, 1000]) == 100)
# the last week only (the same cases as tests/test_search.lua and prices.rs)
D = 86400
crash_h = [7712, 7375, 7232, 6015, 4698, 7097, 5500, 8999, 195, 1500, 1000, 45, 45, 40]
crash_t = [1 * D, 2 * D, 2.3 * D, 4 * D, 5 * D, 6 * D, 7 * D, 9 * D, 13 * D, 15 * D, 15.2 * D, 16 * D, 16.3 * D, 17 * D]
check("recent: the week before the newest sample", len(P.recent_samples(crash_h, crash_t)) == 6)
check("mv of a crashed item follows the last week", P.market_value(crash_h, crash_t) == 195)
check("mv without times: every sample", P.market_value(crash_h) == P.market_value(crash_h, []) and P.market_value(crash_h) > 5000)
check("fewer than 3 in the week: the newest 3", P.recent_samples([10, 20, 30, 40], [1 * D, 2 * D, 3 * D, 30 * D]) == [20, 30, 40])
check("a sample without a time counts as old", P.recent_samples([10, 20, 30, 40], [None, None, None, 30 * D]) == [20, 30, 40])
check("the edge of the window counts", P.recent_samples([1, 2, 3, 4], [0, 7 * D, 8 * D, 14 * D]) == [2, 3, 4])

# AH labels, including legacy keys
check("label new", P.ah_label("6933|1|Alliance") == "Alliance")
check("label legacy", P.ah_label("Stormwind City|Alliance") == "Alliance")
check("label dash", P.ah_label("-Alliance") == "Alliance")

# trend: needs two points 6h apart inside the window
now = 1_000_000
check("trend too close", P.trend([(now - 3600, 100), (now, 90)], 90, now) is None)
check("trend down", round(P.trend([(now - 86400, 100), (now, 90)], 90, now)) == -10)
check("trend outside window", P.trend([(now - 30 * 86400, 100), (now - 3600, 95), (now, 90)], 90, now) is None)

# query language
now = 1_000_000
rows = [
    {"id": 2447, "name": "Peacebloom", "m": 48000, "mv": 50000, "q": 300, "t": now - 3600, "trend": -12.0},
    {"id": 13510, "name": "Flask of the Titans", "m": 1100000, "mv": 1200000, "q": 12, "t": now - 3 * 86400, "trend": None},
]
def find(text, gset=None):
    q = P.parse_query(text)
    return [r["id"] for r in rows if P.match(r, q, now, gset)]
check("name", find("peace") == [2447])
check("two words", find("flask titans") == [13510])
check("id term", find("13510") == [13510])
check("mv>", find("mv>10g") == [13510])
check("min< silver", find("min<5g") == [2447])
check("qty", find("qty>=300") == [2447])
check("age days", find("age>2d") == [13510])
check("trend filter skips unknown", find("trend<-10") == [2447])
check("group set", find("", {13510}) == [13510])
check("categories reported", P.parse_query("t:herb peace")["unsupported"] == ["t:herb"])
check("group parse", P.parse_query("g:flask_stuff")["group"] == "flask stuff")

# log lines lose UI escape codes
check("plain", P.plain("31|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t 49|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t |cffff0000x|r")
      == "31s 49c x")
check("seq", P.seq({1: "a", 3: "c"}) == ["a", None, "c"])

print(f"{passed} passed, {failed} failed")
sys.exit(1 if failed else 0)
