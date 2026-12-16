-- Run with: lua5.1 tests/test_shop.lua   (from the repo root)
-- Drives the purchase state machine with a fake clock and a fake auction house.
local ns = {}
local clock, timers = 0, {}
_G.C_Timer = { After = function(delay, fn) timers[#timers + 1] = { at = clock + delay, fn = fn } end }
local function pump(untilTime)
  while true do
    local idx, best
    for i, t in ipairs(timers) do if not best or t.at < best.at then idx, best = i, t end end
    if not best or best.at > untilTime then break end
    table.remove(timers, idx); clock = best.at; best.fn()
  end
  clock = untilTime
end
local frames = {}
_G.CreateFrame = function()
  local f = { }
  f.RegisterEvent = function() end
  f.SetScript = function(self, n, fn) self.scripts = self.scripts or {}; self.scripts[n] = fn end
  frames[#frames + 1] = f
  return f
end
local money = 1000000
_G.GetMoney = function() return money end
_G.MidasDB = {}
ns.name = "Midas"
_G.date = os.date
ns.IsAHOpen = function() return true end
local guardPct = 10
ns.S = function(k) if k == "priceGuard" then return guardPct end end
local calls = {}
C_AuctionHouse = {
  StartCommoditiesPurchase = function(id, qty) calls[#calls + 1] = "start:" .. id .. ":" .. qty end,
  ConfirmCommoditiesPurchase = function(id, qty) calls[#calls + 1] = "confirm:" .. id .. ":" .. qty end,
  CancelCommoditiesPurchase = function(id) calls[#calls + 1] = "cancel:" .. id end,
  PlaceBid = function(a, amount) calls[#calls + 1] = "bid:" .. a .. ":" .. amount end,
}
assert(loadfile("Midas/Shop.lua"))("Midas", ns)
local S = ns.Shop
local f = frames[#frames]
local function fire(ev, a, b) f.scripts.OnEvent(f, ev, a, b) end

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end
local changes = 0
S.OnChange = function() changes = changes + 1 end

-- happy path: quote -> confirm -> bought
check("quote starts", S.BuyCommodity(7, 20, "Peacebloom") and S.state.step == "quoting")
check("only the quote call was made (nothing bought)", #calls == 1 and calls[1] == "start:7:20")
check("second purchase refused while busy", select(1, S.BuyCommodity(8, 1, "x")) == false)
fire("COMMODITY_PRICE_UPDATED", 480, 9600)
check("quote -> confirm with price", S.state.step == "confirm" and S.state.unit == 480 and S.state.total == 9600)
check("still not bought before Confirm", #calls == 1)
check("confirm is protected from other steps", (function() local s = S.state.step; return s == "confirm" end)())
check("Confirm buys exactly the quoted qty", S.Confirm() and calls[2] == "confirm:7:20" and S.state.step == "buying")
check("Confirm cannot be repeated", S.Confirm() == false and #calls == 2)
fire("COMMODITY_PURCHASE_SUCCEEDED")
check("success", S.state.step == "done" and S.state.message:find("Bought 20 x Peacebloom", 1, true))
S.Reset()
check("reset to idle", S.state.step == "idle")

-- price moves while waiting on Confirm
calls = {}
S.BuyCommodity(7, 5, "Peacebloom"); fire("COMMODITY_PRICE_UPDATED", 100, 500)
fire("COMMODITY_PRICE_UPDATED", 120, 600)
check("price change flagged and total updated", S.state.priceChanged and S.state.total == 600 and S.state.step == "confirm")
check("cancel from confirm calls the server cancel", S.Cancel() and calls[#calls] == "cancel:7" and S.state.step == "idle")

-- price unavailable
S.BuyCommodity(7, 5, "Peacebloom"); fire("COMMODITY_PRICE_UNAVAILABLE")
check("price unavailable fails safely", S.state.step == "failed")
S.Reset()

-- quote timeout
calls = {}
S.BuyCommodity(7, 5, "Peacebloom"); pump(clock + 20)
check("quote timeout fails", S.state.step == "failed" and S.state.message:find("No price quote", 1, true))
S.Reset()

-- not enough gold
money = 100
S.BuyCommodity(7, 5, "Peacebloom"); fire("COMMODITY_PRICE_UPDATED", 480, 2400)
calls = {}
check("insufficient gold blocks confirm", S.Confirm() == false and S.state.step == "failed" and #calls == 0)
S.Reset(); money = 1000000

-- purchase failed / timeout after confirm
S.BuyCommodity(7, 5, "Peacebloom"); fire("COMMODITY_PRICE_UPDATED", 480, 2400); S.Confirm(); fire("COMMODITY_PURCHASE_FAILED")
check("server failure reported", S.state.step == "failed")
S.Reset()
S.BuyCommodity(7, 5, "Peacebloom"); fire("COMMODITY_PRICE_UPDATED", 480, 2400); S.Confirm(); pump(clock + 30)
check("no confirmation after Confirm -> failed with advice", S.state.step == "failed" and S.state.message:find("Check your bags", 1, true))
S.Reset()

-- validation
check("qty must be >= 1", select(1, S.BuyCommodity(7, 0, "x")) == false and select(1, S.BuyCommodity(7, "abc", "x")) == false)
check("fractional qty floored", S.BuyCommodity(7, 2.9, "x") and S.state.qty == 2)
S.Reset()

-- single auction
calls = {}
check("auction goes to confirm without any server call", S.BuyAuction(555, 12345, 9, "Sword") and S.state.step == "confirm" and #calls == 0)
check("auction confirm bids the buyout", S.Confirm() and calls[1] == "bid:555:12345")
pump(clock + 5)
check("auction purchase sent message", S.state.step == "done")
S.Reset()
check("bad listing rejected", select(1, S.BuyAuction(nil, 5, 9, "x")) == false and select(1, S.BuyAuction(1, 0, 9, "x")) == false)

-- AH closing resets an in-progress purchase
S.BuyCommodity(7, 5, "x"); fire("AUCTION_HOUSE_CLOSED")
check("AH close resets", S.state.step == "idle")

-- the protected call must be the FIRST thing a click does: no state change or interface update before it
local orderSnapshot
C_AuctionHouse.StartCommoditiesPurchase = function(id, qty)
  orderSnapshot = { changesSoFar = changes, step = S.state.step }
  calls[#calls + 1] = "start:" .. id .. ":" .. qty
end
local c0 = changes
S.BuyCommodity(7, 3, "Peacebloom")
check("protected call happens before any state/UI update", orderSnapshot and orderSnapshot.changesSoFar == c0 and orderSnapshot.step == "idle")
check("state is updated right after the call", S.state.step == "quoting")
S.Reset()

-- ladder cost and price guard
local L = { { p = 100, q = 10 }, { p = 120, q = 10 }, { p = 150, q = 100 } }
check("ladder: within first listing", S.LadderCost(L, 5) == 500)
check("ladder: spans listings cheapest first", S.LadderCost(L, 15) == 10 * 100 + 5 * 120)
check("ladder: unsorted input handled", S.LadderCost({ { p = 150, q = 100 }, { p = 100, q = 10 } }, 12) == 10 * 100 + 2 * 150)
check("ladder: not enough listed -> nil", S.LadderCost(L, 500) == nil)

calls = {}
S.BuyCommodity(7, 15, "Peacebloom", 1600)
fire("COMMODITY_PRICE_UPDATED", 110, 1700)          -- 6% over expected: inside the 10% guard
check("quote within guard is not flagged", S.state.step == "confirm" and not S.state.warn)
check("confirm works without shift inside guard", S.Confirm() and calls[#calls] == "confirm:7:15")
S.Reset()

S.BuyCommodity(7, 15, "Peacebloom", 1000)
fire("COMMODITY_PRICE_UPDATED", 150, 2250)          -- 125% over: way outside the guard
check("quote far above listings is flagged", S.state.warn and S.state.over > 100)
calls = {}
check("confirm blocked without force", S.Confirm() == false and #calls == 0 and S.state.step == "confirm" and S.state.notice:find("Shift", 1, true))
check("forced confirm buys", S.Confirm(true) and calls[1] == "confirm:7:15" and S.state.step == "buying")
S.Reset()

guardPct = 0
S.BuyCommodity(7, 15, "Peacebloom", 1000); fire("COMMODITY_PRICE_UPDATED", 150, 2250)
check("guard off (0) never flags", not S.state.warn)
S.Reset(); guardPct = 10

S.BuyCommodity(7, 15, "Peacebloom")                 -- no expected total (unknown): no guard
fire("COMMODITY_PRICE_UPDATED", 150, 99999)
check("no expectation = no flag", not S.state.warn)
S.Reset()

-- the game's own error text
S.BuyCommodity(7, 5, "Peacebloom"); fire("UI_ERROR_MESSAGE", 1, "That item is no longer available.")
check("game error while quoting is shown", S.state.step == "failed" and S.state.message:find("That item is no longer available.", 1, true))
S.Reset()
S.BuyCommodity(7, 5, "Peacebloom"); fire("COMMODITY_PRICE_UPDATED", 100, 500); S.Confirm()
fire("UI_ERROR_MESSAGE", 1, "You are too far away.")
check("game error after Confirm is NOT treated as a failure", S.state.step == "buying" and S.state.notice:find("too far away", 1, true))
fire("COMMODITY_PURCHASE_SUCCEEDED")
check("purchase still completes after a stray error", S.state.step == "done")
S.Reset()
check("error with no purchase running is ignored", (function() fire("UI_ERROR_MESSAGE", 1, "Not now"); return S.state.step == "idle" end)())

-- late success after the confirmation timeout
S.BuyCommodity(7, 5, "Peacebloom"); fire("COMMODITY_PRICE_UPDATED", 100, 500); S.Confirm(); pump(clock + 30)
check("timeout after confirm reports failure with advice", S.state.step == "failed")
fire("COMMODITY_PURCHASE_SUCCEEDED")
check("late success after timeout is still recognised", S.state.step == "done" and S.state.message:find("Bought 5", 1, true))
S.Reset()
check("purchase log is kept", MidasDB.shopLog and #MidasDB.shopLog > 10)

-- the game blocks the call (protected function): fail at once with a clear message, no waiting for a timeout
S.BuyCommodity(7, 5, "Peacebloom")
fire("ADDON_ACTION_BLOCKED", "Midas", "StartCommoditiesPurchase()")
check("blocked call fails immediately", S.state.step == "failed" and S.state.message:find("blocked", 1, true) and S.state.message:find("Buy tab", 1, true))
check("blocked function recorded", S.blocked == "StartCommoditiesPurchase()")
pump(clock + 30)
check("blocked purchase does not later time out into another state", S.state.step == "failed")
S.Reset()
S.BuyCommodity(7, 5, "Peacebloom")
fire("ADDON_ACTION_BLOCKED", "SomeOtherAddon", "Foo()")
check("a block attributed to another addon is ignored", S.state.step == "quoting")
S.Reset()
fire("ADDON_ACTION_BLOCKED", "Midas", "PostItem()")
check("a block with no purchase running changes nothing", S.state.step == "idle")

-- recent Shopping filters
MidasDB.shopHistory = nil
S.Remember("  t:herb mv>5g ")
S.Remember("peacebloom")
S.Remember("flask")
S.Remember("Peacebloom")   -- again, other case: moves to the front, no duplicate
check("remember: newest first, trimmed, no duplicates", table.concat(MidasDB.shopHistory, "|") == "Peacebloom|flask|t:herb mv>5g")
S.Remember("   ")
check("remember: blank ignored", #MidasDB.shopHistory == 3)
check("recent: empty text lists all", #S.Recent("") == 3)
check("recent: a part of the text matches", S.Recent("lask")[1] == "flask")
local saved = MidasDB.shopHistory
MidasDB.shopHistory = { "toad", "oak", "oakleaf" }
check("recent: starts-with first, then contains, newest first in each", table.concat(S.Recent("oa"), "|") == "oak|oakleaf|toad")
MidasDB.shopHistory = saved
check("recent: the exact text isn't suggested back", #S.Recent("flask") == 0)
check("recent: case-insensitive", S.Recent("PEACE")[1] == "Peacebloom")
for i = 1, 20 do S.Remember("q" .. i) end
check("remember: capped", #MidasDB.shopHistory == S.HISTORY_MAX and MidasDB.shopHistory[1] == "q20")
check("recent: at most max", #S.Recent("q", 5) == 5)
MidasDB.shopHistory = nil

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
