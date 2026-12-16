-- Run with: lua5.1 tests/test_post.lua   (from the repo root)
local ns = {}
local clock, timers = 0, {}
_G.C_Timer = { After = function(d, fn) timers[#timers + 1] = { at = clock + d, fn = fn } end }
local function pump(t)
  while true do
    local bi, best
    for i, x in ipairs(timers) do if not best or x.at < best.at then bi, best = i, x end end
    if not best or best.at > t then break end
    table.remove(timers, bi); clock = best.at; best.fn()
  end
  clock = t
end
local frames = {}
_G.CreateFrame = function()
  local f = {}
  f.RegisterEvent = function() end
  f.SetScript = function(self, n, fn) self.scripts = self.scripts or {}; self.scripts[n] = fn end
  frames[#frames + 1] = f
  return f
end
_G.MidasDB = {}
_G.date = os.date
ns.name = "Midas"
ns.IsAHOpen = function() return true end
ns.Money = function(c) return ("%dc"):format(c) end        -- plain, easy to assert on
ns.AHLabel = function(key) return key:match("([^|]+)$") end
local calls = {}
_G.ItemLocation = { CreateFromBagAndSlot = function(_, bag, slot) calls[#calls + 1] = "loc:" .. bag .. ":" .. slot; return { bag = bag, slot = slot } end }
C_AuctionHouse = {
  PostCommodity = function(loc, dur, qty, unit) calls[#calls + 1] = ("postc:%d:%d:%d:%d:%d"):format(loc.bag, loc.slot, dur, qty, unit) end,
  PostItem = function(loc, dur, qty, bid, buyout) calls[#calls + 1] = ("posti:%d:%d:%d:%d:%s:%d"):format(loc.bag, loc.slot, dur, qty, tostring(bid), buyout) end,
}
assert(loadfile("Midas/Post.lua"))("Midas", ns)
local P = ns.Post
local f = frames[#frames]
local function fire(ev, a, b) f.scripts.OnEvent(f, ev, a, b) end

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end

-- money parsing / formatting
check("parse 12g 5s 3c", P.ParseMoney("12g 5s 3c") == 120503)
check("parse compact 1g50s", P.ParseMoney("1g50s") == 15000)
check("parse decimal gold", P.ParseMoney("1.5g") == 15000)
check("parse bare number = gold", P.ParseMoney("5") == 50000)
check("parse silver and copper", P.ParseMoney("250s") == 25000 and P.ParseMoney("7c") == 7)
check("parse case/space insensitive", P.ParseMoney("  2G  30S ") == 23000)
check("parse rejects junk", P.ParseMoney("abc") == nil and P.ParseMoney("5x") == nil and P.ParseMoney("") == nil and P.ParseMoney("g") == nil)
check("format plain", P.FormatPlain(120503) == "12g 5s 3c" and P.FormatPlain(7) == "7c" and P.FormatPlain(10000) == "1g" and P.FormatPlain(0) == "0c")
check("format/parse round trip", P.ParseMoney(P.FormatPlain(123456)) == 123456)

-- suggested price
check("suggest: undercut the lowest", P.SuggestPrice(1000, 900, 5) == 995)
check("suggest: never below 1", P.SuggestPrice(3, nil, 10) == 1)
check("suggest: no competition falls back to market", P.SuggestPrice(nil, 850, 5) == 850)
check("suggest: nothing known", P.SuggestPrice(nil, nil, 1) == nil)
check("suggest: match when undercut is 0", P.SuggestPrice(1000, nil, 0) == 1000)

-- AH cut
check("cut: neutral 15%, faction 5%", P.AHCut("6933|1|Neutral") == 0.15 and P.AHCut("6933|1|Alliance") == 0.05)

-- warnings
local function warn(t) return P.Warnings(t) end
check("no warnings for a sane price", #warn({ unit = 1000, qty = 5, vendor = 100, mv = 1000, lowest = 1000, cut = 0.05, deposit = 10, lowPct = 30 }) == 0)
local w = warn({ unit = 50, qty = 5, vendor = 100, mv = 1000, cut = 0.05, lowPct = 30 })
check("below vendor price warns", w[1] and w[1]:find("Below the vendor price", 1, true))
w = warn({ unit = 105, qty = 10, vendor = 100, cut = 0.05, deposit = 0 })
check("above vendor but net of cut below vendor warns", #w == 1 and w[1]:find("auction cut", 1, true) and w[1]:find("less than", 1, true))
w = warn({ unit = 110, qty = 10, vendor = 100, cut = 0.05, deposit = 0 })
check("net still above vendor: no cut warning", #w == 0)
w = warn({ unit = 110, qty = 10, vendor = 100, cut = 0.05, deposit = 80 })
check("deposit can tip it below vendor", #w == 1 and w[1]:find("and deposit", 1, true))
w = warn({ unit = 600, qty = 1, vendor = 0, mv = 1000, lowPct = 30 })
check("way below market warns (40% under)", #w == 1 and w[1]:find("Way below market", 1, true) and w[1]:find("40%", 1, true))
check("30% under exactly does not warn at threshold edge", #warn({ unit = 700, qty = 1, mv = 1000, lowPct = 30 }) == 0)
check("low-price warning can be turned off", #warn({ unit = 100, qty = 1, mv = 1000, lowPct = 0 }) == 0)
w = warn({ unit = 400, qty = 1, mv = 0, lowest = 1000, lowPct = 30 })
check("under half the cheapest listing warns", #w == 1 and w[1]:find("half", 1, true))
check("several problems give several warnings", #warn({ unit = 10, qty = 1, vendor = 100, mv = 1000, lowest = 1000, lowPct = 30 }) == 3)
check("no vendor data, no market data: silent", #warn({ unit = 5, qty = 1 }) == 0)

-- duration detection from deposits
local function depositFn(ratios) return function(id, d, qty) return math.floor(1000 * ratios[d]) end end
check("detect 2/8/24 hours (1:4:12)", P.DetectDurations(depositFn({ 1, 4, 12 })) and P.durations[1].label == "2 hours" and P.durations[3].label == "24 hours" and P.durationsKnown)
P.durationsKnown = false
check("detect 12/24/48 hours (1:2:4)", P.DetectDurations(depositFn({ 1, 2, 4 })) and P.durations[1].label == "12 hours" and P.durations[3].label == "48 hours")
P.durations[1].label, P.durations[2].label, P.durations[3].label = "Short", "Medium", "Long"; P.durationsKnown = false
check("unrecognised ratio leaves generic labels", P.DetectDurations(depositFn({ 1, 3, 5 })) == nil and P.durations[1].label == "Short" and not P.durationsKnown)
check("errors in the deposit call are survived", P.DetectDurations(function() error("nope") end) == nil)
check("zero deposits are not trusted", P.DetectDurations(function() return 0 end) == nil)

-- posting: the protected call is the FIRST thing that happens
local changes = 0
P.OnChange = function() changes = changes + 1 end
local snapshot
C_AuctionHouse.PostCommodity = function(loc, dur, qty, unit)
  snapshot = { changes = changes, step = P.state.step }
  calls[#calls + 1] = ("postc:%d:%d:%d:%d:%d"):format(loc.bag, loc.slot, dur, qty, unit)
end
calls = {}
local c0 = changes
local ok = P.Submit({ kind = "commodity", bag = 0, slot = 3, itemID = 7, name = "Peacebloom", qty = 20, unit = 480, duration = 3 })
check("commodity post sends the right arguments", ok and calls[#calls] == "postc:0:3:3:20:480")
check("protected call came before any state/UI update", snapshot and snapshot.changes == c0 and snapshot.step == "idle")
check("state is 'posting' right after", P.state.step == "posting")
check("second post refused while busy", select(1, P.Submit({ kind = "commodity", bag = 0, slot = 3, itemID = 7, name = "x", qty = 1, unit = 1, duration = 1 })) == false)
fire("AUCTION_HOUSE_AUCTION_CREATED")
check("success event completes the post", P.state.step == "done" and P.state.message:find("Posted 20 x Peacebloom", 1, true))
check("the message says what it is worth if all sell and after the cut", P.state.message:find("480c each", 1, true)
  and P.state.message:find("9600c", 1, true) and P.state.message:find("9120c", 1, true) and P.state.message:find("5% AH cut", 1, true))
check("the totals are kept in the state", P.state.total == 9600 and P.state.net == 9120)
local t7, n7 = P.SaleSummary(7, 120000, 0.15)
check("sale summary: 7 units at 12g with the 15% neutral cut", t7 == 840000 and n7 == 714000)
pump(clock + 10)
check("later timer cannot undo a finished post", P.state.step == "done")
P.Reset()

-- single item post: no bid argument, buyout only
calls = {}
P.Submit({ kind = "item", bag = 1, slot = 2, itemID = 9, name = "Sword", qty = 1, unit = 99999, duration = 2 })
check("item post sends a starting bid equal to the buyout", calls[#calls] == "posti:1:2:2:1:99999:99999")
fire("AUCTION_HOUSE_AUCTION_CREATED"); P.Reset()

-- throttle: a busy AH must not receive the post at all (readiness is tracked by the caller, not queried here)
calls = {}
local okT, errT = P.Submit({ kind = "commodity", bag = 0, slot = 1, itemID = 1, name = "x", qty = 1, unit = 5, duration = 1, ready = false })
check("busy AH: post is not sent, with a helpful message", okT == false and errT:find("busy", 1, true) and #calls == 0 and P.state.step == "idle")
P.Submit({ kind = "commodity", bag = 0, slot = 1, itemID = 1, name = "x", qty = 1, unit = 5, duration = 1, ready = true })
check("ready AH: post is sent", #calls > 0 and P.state.step == "posting")
fire("AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED")
check("dropped request is reported as not posted", P.state.step == "failed" and P.state.message:find("dropped", 1, true) and P.state.message:find("Nothing was posted", 1, true))
P.Reset()
-- timeout failure carries the game's error text
P.Submit({ kind = "commodity", bag = 0, slot = 1, itemID = 1, name = "Giant Egg", qty = 1, unit = 5, duration = 1, before = 3, countFn = function() return 3 end })
fire("UI_ERROR_MESSAGE", 1, "That item cannot be auctioned.")
pump(clock + 10)
check("timeout message includes the game's error", P.state.step == "failed" and P.state.message:find("That item cannot be auctioned.", 1, true))
P.Reset()

-- item kind comes from the game (by item location), with fallbacks
_G.Enum = { ItemCommodityStatus = { Unknown = 0, Item = 1, Commodity = 2 } }
local seenArg
C_AuctionHouse.GetItemCommodityStatus = function(arg) seenArg = arg; return 2 end
local kind, src = P.Kind(3, 2, 12207)
check("Kind: asks the game with the item LOCATION, not an item key", kind == "commodity" and src == "game" and type(seenArg) == "table" and seenArg.bag == 3 and seenArg.slot == 2)
C_AuctionHouse.GetItemCommodityStatus = function() return 1 end
check("Kind: game says single item", P.Kind(0, 1, 5) == "item")
C_AuctionHouse.GetItemCommodityStatus = function() return true end
check("Kind: boolean true means commodity", P.Kind(0, 1, 5) == "commodity")
C_AuctionHouse.GetItemCommodityStatus = function() return false end
check("Kind: boolean false means single item", P.Kind(0, 1, 5) == "item")
C_AuctionHouse.GetItemCommodityStatus = function() return 0 end
_G.C_Item = { GetItemMaxStackSizeByID = function() return 20 end }
local k2, s2 = P.Kind(0, 1, 5)
check("Kind: unknown status falls back to stack size (stackable = commodity)", k2 == "commodity" and s2 == "guess")
_G.C_Item = { GetItemMaxStackSizeByID = function() return 1 end }
check("Kind: unstackable falls back to single item", P.Kind(0, 1, 5) == "item")
C_AuctionHouse.GetItemCommodityStatus = function() error("Usage: ...") end
_G.C_Item = { GetItemInfo = function() return "x", "", 1, 1, 1, "", "", 20 end }
check("Kind: an erroring API falls back to GetItemInfo's stack size", P.Kind(0, 1, 5) == "commodity")
C_AuctionHouse.GetItemCommodityStatus = nil

-- Inspect describes the situation and survives missing/erroring APIs
_G.C_Item = { DoesItemExist = function() return true end, GetItemID = function() return 7 end, GetStackCount = function() return 20 end, IsBound = function() return false end }
C_AuctionHouse.IsSellItemValid = function() return true end
C_AuctionHouse.GetItemKeyFromItem = function() return { itemID = 7 } end
C_AuctionHouse.GetItemCommodityStatus = function() return 2 end
C_AuctionHouse.CalculateCommodityDeposit = function(id, d, q) return d * 10 end
local info = P.Inspect({ kind = "commodity", bag = 0, slot = 1, itemID = 7, qty = 20, unit = 480, duration = 2 })
check("Inspect lists the arguments with their types", info:find("qty=20(number)", 1, true) and info:find("unit=480(number)", 1, true) and info:find("dur=2(number)", 1, true))
check("Inspect lists the game's view of the item", info:find("item.exists=true", 1, true) and info:find("item.id(expect 7)=7", 1, true) and info:find("sellValid=true", 1, true))
check("Inspect lists deposits per duration", info:find("deposit[1]=10", 1, true) and info:find("deposit[3]=30", 1, true))
check("Inspect survives a missing API", (function() C_Item.DoesItemExist = nil; local t = P.Inspect({ kind = "item", bag = 0, slot = 1, itemID = 7, qty = 1, unit = 5, duration = 1 }); C_Item.DoesItemExist = function() return true end; return t:find("item.exists=ERR", 1, true) ~= nil end)())
C_AuctionHouse.IsSellItemValid, C_AuctionHouse.GetItemKeyFromItem, C_AuctionHouse.GetItemCommodityStatus, C_AuctionHouse.CalculateCommodityDeposit = nil, nil, nil, nil

-- this client's post calls return false even on success: the return value must not decide anything
local realPostItem = C_AuctionHouse.PostItem
local bagNow = 5
C_AuctionHouse.PostItem = function() bagNow = 4; return false end      -- "returns false" but the item left the bags
local okF = P.Submit({ kind = "item", bag = 3, slot = 2, itemID = 12207, name = "Giant Egg", qty = 1, unit = 257, duration = 2, before = 5, countFn = function() return bagNow end })
check("a false return does not fail the post", okF == true and P.state.step == "posting")
pump(clock + 1.2)
check("success is recognised from the bags changing, despite the false return", P.state.step == "done" and P.state.message:find("Posted 1 x Giant Egg", 1, true))
P.Reset()

-- a real failure: false returned AND nothing changes -> failed after the wait, with evidence in the log
bagNow = 5
C_AuctionHouse.PostItem = function() return false end
C_AuctionHouse.IsSellItemValid = function() return true end
P.Submit({ kind = "item", bag = 3, slot = 2, itemID = 12207, name = "Giant Egg", qty = 1, unit = 257, duration = 2, before = 5, countFn = function() return bagNow end })
pump(clock + 3)
check("still pending while we wait for the bags to change", P.state.step == "posting")
pump(clock + 10)
check("nothing changed -> failed with a clear message", P.state.step == "failed" and P.state.message:find("No confirmation", 1, true))
check("the failure logs the inspection", (function()
  for _, l in ipairs(MidasDB.postLog) do if l:find("no confirmation; details:", 1, true) then return true end end
  return false
end)())
P.Reset()

-- an item the game says cannot be sold: the failure carries the game's reason
C_AuctionHouse.IsSellItemValid = function(loc, display)
  if display then fire("UI_ERROR_MESSAGE", 1, "Quest items can't be sold at the auction house.") end
  return false
end
P.Submit({ kind = "item", bag = 3, slot = 2, itemID = 12207, name = "Giant Egg", qty = 1, unit = 257, duration = 2, before = 5, countFn = function() return bagNow end })
pump(clock + 10)
check("unsellable item: failure states the game's reason", P.state.step == "failed" and P.state.message:find("Quest items can't be sold", 1, true) and P.state.message:find("Not posted", 1, true))
P.Reset()
check("CheckSellable returns false plus the reason", select(1, P.CheckSellable(3, 2)) == false and select(2, P.CheckSellable(3, 2)) == "Quest items can't be sold at the auction house.")
C_AuctionHouse.IsSellItemValid = function() return true end
check("CheckSellable true for a sellable item", P.CheckSellable(0, 1) == true)
C_AuctionHouse.IsSellItemValid = nil
check("CheckSellable unavailable -> nil", P.CheckSellable(0, 1) == nil)
C_AuctionHouse.PostItem = realPostItem

-- validation (nothing is sent)
calls = {}
check("price must be >= 1", select(1, P.Submit({ kind = "commodity", bag = 0, slot = 1, itemID = 1, name = "x", qty = 1, unit = 0, duration = 1 })) == false)
check("quantity must be >= 1", select(1, P.Submit({ kind = "commodity", bag = 0, slot = 1, itemID = 1, name = "x", qty = 0, unit = 5, duration = 1 })) == false)
check("nothing was sent for invalid input", #calls == 0)

-- failure paths
P.Submit({ kind = "commodity", bag = 0, slot = 1, itemID = 1, name = "Peacebloom", qty = 5, unit = 50, duration = 1 })
fire("AUCTION_HOUSE_POST_ERROR")
check("post error reported", P.state.step == "failed")
P.Reset()
P.Submit({ kind = "commodity", bag = 0, slot = 1, itemID = 1, name = "Peacebloom", qty = 5, unit = 50, duration = 1 })
fire("ADDON_ACTION_BLOCKED", "Midas", "PostCommodity()")
check("blocked call fails at once", P.state.step == "failed" and P.state.message:find("blocked", 1, true))
P.Reset()
P.Submit({ kind = "commodity", bag = 0, slot = 1, itemID = 1, name = "Peacebloom", qty = 5, unit = 50, duration = 1 })
fire("ADDON_ACTION_BLOCKED", "OtherAddon", "Foo()")
check("another addon's block is ignored", P.state.step == "posting")
fire("UI_ERROR_MESSAGE", 1, "Not enough money for the deposit.")
check("game error text is kept as a notice, post stays pending", P.state.step == "posting" and P.state.notice:find("deposit", 1, true))
P.Reset()

-- no success event: confirmed by the bag count dropping, else reported as unknown
local bag = 10
P.Submit({ kind = "commodity", bag = 0, slot = 1, itemID = 1, name = "Peacebloom", qty = 5, unit = 50, duration = 1, before = 10, countFn = function() return bag end })
bag = 5
pump(clock + 10)
check("timeout + items left the bags = posted", P.state.step == "done")
P.Reset()
bag = 10
P.Submit({ kind = "commodity", bag = 0, slot = 1, itemID = 1, name = "Peacebloom", qty = 5, unit = 50, duration = 1, before = 10, countFn = function() return bag end })
pump(clock + 10)
check("timeout + bags unchanged = failed with advice", P.state.step == "failed" and P.state.message:find("My auctions", 1, true))
P.Reset()
P.Submit({ kind = "commodity", bag = 0, slot = 1, itemID = 1, name = "x", qty = 1, unit = 5, duration = 1 })
fire("AUCTION_HOUSE_CLOSED")
check("closing the AH resets a pending post", P.state.step == "idle")
check("post log is kept", MidasDB.postLog and #MidasDB.postLog > 5)

-- Repost advice: should an undercut auction be cancelled and reposted? (amounts in copper)
local A = P.RepostAdvice
check("sold auctions just say so", A({ sold = true, mine = 100, lowest = 50 }).verdict == "sold")
check("no price data: unknown", A({ mine = 100 }).verdict == "unknown")
check("cheapest or tied: lowest", A({ mine = 2097, lowest = 2097, mv = 2173, qty = 4 }).verdict == "lowest")
-- your auctions on 2026-12-14:
local plague = A({ mine = 2140, lowest = 2097, mv = 2173, qty = 4, undercut = 1, deposit = 40 })
check("Plaguebloom 4 at 21.40s vs 20.97s: 1.76s in all, leave it", plague.verdict == "leave" and plague.gain == 176)
check("Fel-Tainted Flesh 3 at 30s vs 29s: leave it", A({ mine = 3000, lowest = 2900, mv = 1244, qty = 3, undercut = 1 }).verdict == "leave")
local poultice = A({ mine = 12400, lowest = 10000, mv = 22592, qty = 15, undercut = 1 })
check("Powerful Poultice: someone dumps at under half the usual price, wait", poultice.verdict == "wait"
  and poultice.text:find("don't follow them down", 1, true) ~= nil)
local helm = A({ mine = 22500, lowest = 10585, mv = 11142, qty = 1, undercut = 1, deposit = 300 })
check("Heavy Lamellar Helm at twice the lowest: repost just under it", helm.verdict == "repost" and helm.price == 10584
  and helm.short == "repost 10584c")
check("the repost text says how: cancel, collect from the mailbox, repost, and the deposit lost",
  helm.text:find("collect the item from your mailbox", 1, true) ~= nil and helm.text:find("300c", 1, true) ~= nil)
check("Painbringer at 24.48g vs 5g: repost", A({ mine = 244800, lowest = 50000, mv = 51527, qty = 1, undercut = 1 }).verdict == "repost")
-- the deposit decides close calls
check("a gain bigger than 5s but not bigger than the deposit: leave", A({ mine = 2000, lowest = 1000, qty = 1, undercut = 0,
  deposit = 1500 }).verdict == "leave")
check("the same gain with a small deposit: repost", A({ mine = 2000, lowest = 1000, qty = 1, undercut = 0, deposit = 10 }).verdict == "repost")
-- never undercut below your crafting break-even
local belowFloor = A({ mine = 9000, lowest = 7000, mv = 8500, qty = 20, undercut = 1, floor = 7900 })
check("matching the lowest would be under your break-even: leave", belowFloor.verdict == "leave"
  and belowFloor.text:find("break-even", 1, true) ~= nil)
check("a dump is only 'wait' if your price isn't far above the usual one", A({ mine = 50000, lowest = 1000, mv = 5000,
  qty = 1, undercut = 1 }).verdict == "repost")

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
