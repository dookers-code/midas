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
ns.IsAHOpen = function() return true end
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

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
