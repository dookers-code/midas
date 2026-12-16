local _, ns = ...

-- Posting: pure helpers (money parsing, suggested price, warnings, duration detection) plus a small state
-- machine around the protected PostCommodity / PostItem calls.
-- Protected calls only work as the direct result of a real click, with nothing before them: Submit() is meant
-- to be called as the FIRST thing a click handler does, and does its own plain-Lua checks, then the call, then
-- all bookkeeping. (Verified the hard way with the purchase calls.)
local P = {}
ns.Post = P

---------------------------------------------------------------------------
-- money
---------------------------------------------------------------------------
-- "12g 5s 3c", "1g50s", "1.5g", "250s", "3g"; a bare number is gold. Returns copper (integer) or nil.
function P.ParseMoney(text)
  text = (text or ""):lower():gsub("%s+", "")
  if text == "" then return nil end
  if text:match("^%d*%.?%d+$") then return math.floor(tonumber(text) * 10000 + 0.5) end
  local total, rest, any = 0, text, false
  while rest ~= "" do
    local num, unit, tail = rest:match("^(%d*%.?%d+)([gsc])(.*)$")
    if not num then return nil end
    local mult = (unit == "g" and 10000) or (unit == "s" and 100) or 1
    total = total + tonumber(num) * mult
    rest, any = tail, true
  end
  if not any then return nil end
  return math.floor(total + 0.5)
end

-- Plain-text money for edit boxes (no colour codes): 123456 -> "12g 34s 56c"
function P.FormatPlain(copper)
  if not copper then return "" end
  copper = math.floor(copper + 0.5)
  local g, s, c = math.floor(copper / 10000), math.floor(copper / 100) % 100, copper % 100
  local out = {}
  if g > 0 then out[#out + 1] = g .. "g" end
  if s > 0 then out[#out + 1] = s .. "s" end
  if c > 0 or #out == 0 then out[#out + 1] = c .. "c" end
  return table.concat(out, " ")
end

---------------------------------------------------------------------------
-- pricing
---------------------------------------------------------------------------
-- Price to list at: just under the cheapest competing listing; falls back to market value.
function P.SuggestPrice(lowest, mv, undercut)
  undercut = math.max(0, undercut or 0)
  if lowest and lowest > 0 then return math.max(1, lowest - undercut) end
  if mv and mv > 0 then return math.max(1, math.floor(mv)) end
  return nil
end

-- Auction house cut: 15% at the neutral AHs, 5% at faction AHs (Classic rules; an estimate).
-- Should an auction of yours be cancelled and reposted? Cancelling forfeits its deposit and the item comes
-- back by mail, so a small undercut on a cheap item isn't worth it; a price far above everyone else's is.
-- a = { sold, mine (your price per item), qty, lowest (cheapest listing per item), mv (usual price),
--       deposit (what reposting this quantity costs, nil if unknown), floor (your crafting break-even, or nil),
--       undercut (copper under the lowest to list at) }
-- Returns { verdict = "sold" | "lowest" | "wait" | "leave" | "repost" | "unknown", short = list text,
--           text = the reasoning, price = what to repost at (repost only), gain = copper gained by repricing }
P.MIN_REPOST_GAIN = 500   -- reprice only if the whole auction gets at least 5s cheaper: less isn't worth the bother
P.DUMPED = 0.6            -- lowest under 60% of the usual price: someone is dumping

function P.RepostAdvice(a)
  local M = ns.Money
  if a.sold then return { verdict = "sold", short = "sold", text = "Sold: the gold is in your mailbox." } end
  local mine, qty, lowest, mv = a.mine or 0, math.max(1, a.qty or 1), a.lowest, a.mv
  if not lowest or lowest <= 0 then
    return { verdict = "unknown", short = "no data", text = "No current price for this item: scan, then check again." }
  end
  if mine <= lowest + 0.5 then
    return { verdict = "lowest", short = "lowest", text = "Yours is the cheapest (or tied for it): leave it." }
  end
  if mv and mv > 0 and lowest < mv * P.DUMPED and mine <= mv * 1.1 then
    return { verdict = "wait", short = "wait (dump)", text = ("Someone is selling far under the usual price (lowest %s, "
      .. "usually %s). Once theirs are bought, yours are next: don't follow them down."):format(M(lowest), M(mv)) }
  end
  local price = P.SuggestPrice(lowest, mv, a.undercut)
  if a.floor and price < a.floor then
    return { verdict = "leave", short = "leave (break-even)", text = ("Matching the lowest (%s) would be under what it "
      .. "costs you to craft (break-even %s): leave it, and craft something else meanwhile."):format(M(price), M(a.floor)) }
  end
  local gain = (mine - price) * qty
  local cost = a.deposit or 0
  if gain < P.MIN_REPOST_GAIN or gain <= cost then
    return { verdict = "leave", short = "leave it", gain = gain, text = ("Undercut by %s each, %s in all%s: not worth "
      .. "cancelling over. Leave it."):format(M(mine - lowest), M(gain),
      a.deposit and (", and a repost costs a %s deposit"):format(M(a.deposit)) or "") }
  end
  return { verdict = "repost", short = "repost " .. M(price), price = price, gain = gain,
    text = ("Undercut by %s each (lowest %s%s). Cancel it, collect the item from your mailbox, and repost at %s.%s"):format(
      M(mine - lowest), M(lowest), mv and mv > 0 and (", usually " .. M(mv)) or "", M(price),
      a.deposit and (" Cancelling loses its deposit (about %s)."):format(M(a.deposit)) or "") }
end

function P.AHCut(ahKey)
  local label = ns.AHLabel and ns.AHLabel(ahKey or "") or ""
  return label == "Neutral" and 0.15 or 0.05
end

-- spec: unit (price per unit), qty, vendor (vendor sell price per unit), mv, lowest, cut, deposit, lowPct
-- Returns a list of warning strings (empty = nothing to worry about).
function P.Warnings(spec)
  local w = {}
  local unit, qty = spec.unit or 0, math.max(1, spec.qty or 1)
  local vendor = spec.vendor or 0
  if vendor > 0 and unit < vendor then
    w[#w + 1] = ("Below the vendor price: a vendor pays %s each, you are listing at %s each."):format(ns.Money(vendor), ns.Money(unit))
  elseif vendor > 0 and spec.cut then
    local net = unit * qty * (1 - spec.cut) - (spec.deposit or 0)
    if net < vendor * qty then
      w[#w + 1] = ("After the %d%% auction cut%s you would net %s, less than the %s a vendor pays for %d."):format(
        math.floor(spec.cut * 100 + 0.5), (spec.deposit and spec.deposit > 0) and " and deposit" or "",
        ns.Money(math.max(0, net)), ns.Money(vendor * qty), qty)
    end
  end
  local lowPct = spec.lowPct or 0
  if lowPct > 0 and spec.mv and spec.mv > 0 and unit < spec.mv * (1 - lowPct / 100) then
    w[#w + 1] = ("Way below market: %d%% under the market value of %s each."):format(
      math.floor((1 - unit / spec.mv) * 100 + 0.5), ns.Money(spec.mv))
  end
  if spec.lowest and spec.lowest > 0 and unit < spec.lowest * 0.5 then
    w[#w + 1] = ("Less than half of the cheapest listing right now (%s each)."):format(ns.Money(spec.lowest))
  end
  return w
end

---------------------------------------------------------------------------
-- item facts
---------------------------------------------------------------------------
-- "commodity" (sold by quantity at a unit price) or "item" (a single auction with a buyout).
-- The game classifies the item itself: GetItemCommodityStatus takes the ITEM LOCATION (not an item key) and
-- returns Enum.ItemCommodityStatus (Item = 1, Commodity = 2, Unknown = 0) or possibly a boolean. Falls back to
-- "stackable = commodity" only if that gives no answer. Returns kind, source (for the log).
function P.Kind(bag, slot, itemID)
  local api = C_AuctionHouse
  if ItemLocation and ItemLocation.CreateFromBagAndSlot and api and api.GetItemCommodityStatus then
    local ok, status = pcall(function() return api.GetItemCommodityStatus(ItemLocation:CreateFromBagAndSlot(bag, slot)) end)
    if ok then
      local enum = Enum and Enum.ItemCommodityStatus
      if status == true or (enum and status == enum.Commodity) then return "commodity", "game" end
      if status == false or (enum and status == enum.Item) then return "item", "game" end
    end
  end
  local maxStack
  if C_Item and C_Item.GetItemMaxStackSizeByID then
    local ok, v = pcall(C_Item.GetItemMaxStackSizeByID, itemID)
    if ok then maxStack = tonumber(v) end
  end
  if not maxStack and C_Item and C_Item.GetItemInfo then
    local info = { C_Item.GetItemInfo(itemID) }
    maxStack = type(info[1]) == "table" and info[1].stackCount or info[8]
  end
  return (maxStack and maxStack > 1) and "commodity" or "item", "guess"
end

-- What a vendor pays for one of the item, in copper (0 if it can't be sold to a vendor or is unknown).
function P.VendorPrice(itemID)
  if not (C_Item and C_Item.GetItemInfo) then return 0 end
  local info = { C_Item.GetItemInfo(itemID) }
  local price = type(info[1]) == "table" and info[1].sellPrice or info[11]
  return tonumber(price) or 0
end

-- Ask the game whether this bag item can be auctioned at all. With displayError the game also reports WHY
-- through its error text, which we capture. Returns true / false, reason; nil when the check is unavailable.
function P.CheckSellable(bag, slot)
  if not (C_AuctionHouse and C_AuctionHouse.IsSellItemValid and ItemLocation and ItemLocation.CreateFromBagAndSlot) then return nil end
  P.captureError, P.capturing = nil, true
  local ok, valid = pcall(function()
    return C_AuctionHouse.IsSellItemValid(ItemLocation:CreateFromBagAndSlot(bag, slot), true)
  end)
  P.capturing = false
  if not ok then return nil end
  if valid == false then return false, P.captureError end
  return true
end

-- A one-line description of everything the game could object to about a post, for the log. Safe to call
-- after a refused post: it only reads.
function P.Inspect(spec)
  local out = {}
  local function add(name, fn)
    local ok, a, b = pcall(fn)
    out[#out + 1] = ("%s=%s"):format(name, ok and (tostring(a) .. (b ~= nil and ("/" .. tostring(b)) or "")) or ("ERR " .. tostring(a)))
  end
  out[#out + 1] = ("args: kind=%s bag=%s slot=%s item=%s qty=%s(%s) unit=%s(%s) dur=%s(%s) bid=%s"):format(
    tostring(spec.kind), tostring(spec.bag), tostring(spec.slot), tostring(spec.itemID), tostring(spec.qty), type(spec.qty),
    tostring(spec.unit), type(spec.unit), tostring(spec.duration), type(spec.duration), tostring(spec.bid or spec.unit))
  local loc = spec.loc or (ItemLocation and ItemLocation:CreateFromBagAndSlot(spec.bag, spec.slot))
  if loc then
    add("loc.valid", function() return loc.IsValid and loc:IsValid() end)
    add("loc.bagslot", function() return loc.GetBagAndSlot and loc:GetBagAndSlot() end)
    add("item.exists", function() return C_Item.DoesItemExist(loc) end)
    add("item.id(expect " .. tostring(spec.itemID) .. ")", function() return C_Item.GetItemID(loc) end)
    add("item.stack", function() return C_Item.GetStackCount(loc) end)
    add("item.bound", function() return C_Item.IsBound(loc) end)
    add("sellValid", function() return C_AuctionHouse.IsSellItemValid(loc, false) end)
    add("commodityStatus(loc)", function() return C_AuctionHouse.GetItemCommodityStatus(loc) end)
    add("Kind()", function() return P.Kind(spec.bag, spec.slot, spec.itemID) end)
    -- both styles of duration value: 1/2/3 (an index) and hours (2/8/12/24/48); the game's answers show which it accepts
    for _, d in ipairs({ 1, 2, 3, 8, 12, 24, 48 }) do
      add("deposit[" .. d .. "]", function()
        if spec.kind == "commodity" then return C_AuctionHouse.CalculateCommodityDeposit(spec.itemID, d, spec.qty) end
        return C_AuctionHouse.CalculateItemDeposit(loc, d, spec.qty)
      end)
    end
  else
    out[#out + 1] = "no ItemLocation"
  end
  add("throttleReady", function() return C_AuctionHouse.IsThrottledMessageSystemReady() end)
  add("PostItem/PostCommodity types", function() return type(C_AuctionHouse.PostItem), type(C_AuctionHouse.PostCommodity) end)
  return table.concat(out, " | ")
end

---------------------------------------------------------------------------
-- durations
---------------------------------------------------------------------------
-- The duration argument is an index (1, 2, 3); what it means in hours differs between rulesets. Work it
-- out from the deposit the game itself charges: deposits scale with duration (2h:8h:24h is 1:4:12,
-- 12h:24h:48h is 1:2:4). If that can't be determined the labels stay generic.
P.durations = { { value = 1, label = "Short" }, { value = 2, label = "Medium" }, { value = 3, label = "Long" } }
P.durationsKnown = false

function P.DetectDurations(depositFn, sampleItems)
  for _, id in ipairs(sampleItems or { 4306, 4338, 2589, 2447 }) do
    local ok1, d1 = pcall(depositFn, id, 1, 200)
    local ok2, d2 = pcall(depositFn, id, 2, 200)
    local ok3, d3 = pcall(depositFn, id, 3, 200)
    if ok1 and ok2 and ok3 and type(d1) == "number" and d1 > 0 and type(d2) == "number" and type(d3) == "number" then
      local r2, r3 = d2 / d1, d3 / d1
      local labels
      if math.abs(r2 - 4) < 0.6 and math.abs(r3 - 12) < 1.8 then labels = { "2 hours", "8 hours", "24 hours" }
      elseif math.abs(r2 - 2) < 0.3 and math.abs(r3 - 4) < 0.6 then labels = { "12 hours", "24 hours", "48 hours" } end
      if labels then
        for i = 1, 3 do P.durations[i].label = labels[i] end
        P.durationsKnown = true
        return labels
      end
    end
  end
  return nil
end

---------------------------------------------------------------------------
-- posting (state machine)
---------------------------------------------------------------------------
local TIMEOUT = 6
local state = { step = "idle" }
P.state = state
local token = 0

local function log(msg)
  MidasDB.postLog = MidasDB.postLog or {}
  table.insert(MidasDB.postLog, (date and date("%H:%M:%S ") or "") .. msg)
  while #MidasDB.postLog > 40 do table.remove(MidasDB.postLog, 1) end
end

local function notify() if P.OnChange then P.OnChange(state) end end

local function set(fields)
  for k in pairs(state) do state[k] = nil end
  state.step = "idle"
  for k, v in pairs(fields or {}) do state[k] = v end
  notify()
end

function P.Reset() token = token + 1; set({}) end
function P.Busy() return state.step == "posting" end

local function fail(msg)
  log("FAILED: " .. msg)
  token = token + 1
  set({ step = "failed", message = msg, name = state.name, itemID = state.itemID })
end

-- What a finished post is worth: total if every unit sells, and what is left after the AH cut.
function P.SaleSummary(qty, unit, cut)
  local total = qty * unit
  local net = math.floor(total * (1 - cut))
  return total, net
end

local function done()
  local qty, unit, name = state.qty or 0, state.unit or 0, state.name or "item"
  local cut = P.AHCut(ns.CurrentAHKey and ns.CurrentAHKey() or "")
  local total, net = P.SaleSummary(qty, unit, cut)
  local msg = ("Posted %d x %s at %s each. If all sell: %s (about %s after the %d%% AH cut)."):format(
    qty, name, ns.Money(unit), ns.Money(total), ns.Money(net), math.floor(cut * 100 + 0.5))
  log("posted: " .. msg)
  if ns.Ledger then pcall(ns.Ledger.Posted, state.itemID, name, qty, unit, state.deposit, state.duration) end
  token = token + 1
  set({ step = "done", message = msg, name = name, itemID = state.itemID, qty = qty, unit = unit, total = total, net = net })
end

-- spec: kind ("commodity" | "item"), bag, slot, itemID, name, qty, unit, duration, countFn (optional: current
-- number of that item in bags, used to confirm the post if the success event never arrives), before (count before)
function P.Submit(spec)
  if P.Busy() then return false, "A post is already in progress." end
  if not ns.IsAHOpen() then return false, "Open the auction house first." end
  local unit = math.floor(tonumber(spec.unit) or 0)
  local qty = math.floor(tonumber(spec.qty) or 0)
  if unit < 1 then return false, "Enter a price of at least 1 copper." end
  if qty < 1 then return false, "Enter a quantity of at least 1." end
  if not (ItemLocation and ItemLocation.CreateFromBagAndSlot) then return false, "This client has no ItemLocation support." end
  local api = C_AuctionHouse
  if spec.kind == "commodity" and not api.PostCommodity then return false, "This client has no PostCommodity." end
  if spec.kind ~= "commodity" and not api.PostItem then return false, "This client has no PostItem." end
  -- The AH throttles requests; one sent while it is not ready can be dropped silently. The caller tracks
  -- readiness ahead of time (spec.ready == false) so that no game query runs between the click and the call.
  if spec.ready == false then
    log("post not sent: the auction house is busy (throttled)")
    return false, "The auction house is busy. Wait a second and press Post again."
  end

  token = token + 1
  local tok = token
  local loc = spec.loc or ItemLocation:CreateFromBagAndSlot(spec.bag, spec.slot)
  -- THE PROTECTED CALL: first, before any state or interface changes.
  local r1, r2
  if spec.kind == "commodity" then
    r1, r2 = api.PostCommodity(loc, spec.duration, qty, unit)
  else
    -- Single items need a starting bid as well as a buyout on this ruleset (a post with no bid was
    -- silently ignored). Bid = buyout makes it a plain buy-it-now listing.
    r1, r2 = api.PostItem(loc, spec.duration, qty, spec.bid or unit, unit)
  end
  -- NOTE: this client's post calls return `false` even when the post succeeds (verified in game), so the
  -- return value says nothing. Success is judged below by the items leaving the bags / the server's reply.
  set({ step = "posting", itemID = spec.itemID, name = spec.name, qty = qty, unit = unit, kind = spec.kind,
        deposit = spec.deposit, duration = spec.duration })
  log(("post call returned: %s, %s"):format(tostring(r1), tostring(r2)))
  log(("post sent: %s (id %s) x%d at %d (%s, bag %s slot %s, duration %s)"):format(tostring(spec.name), tostring(spec.itemID),
    qty, unit, tostring(spec.kind), tostring(spec.bag), tostring(spec.slot), tostring(spec.duration)))
  -- No success event is relied on. Watch the bags: once the items are gone the post went through.
  local polls = math.floor(TIMEOUT / 0.5)
  local function check(n)
    if tok ~= token or state.step ~= "posting" then return end
    if spec.countFn and spec.before and spec.countFn(spec.itemID) < spec.before then
      done()
      return
    end
    if n < polls then
      C_Timer.After(0.5, function() check(n + 1) end)
      return
    end
    -- still nothing: report it, and record what the game thinks so the cause can be found
    local sellable, reason = P.CheckSellable(spec.bag, spec.slot)
    log("no confirmation; details: " .. P.Inspect(spec))
    local why
    if sellable == false then
      why = "Not posted. " .. (reason or "The game says this item cannot be sold at the auction house.")
    else
      why = "No confirmation from the game. Check My auctions before posting again."
      if state.notice then why = why .. " The game said: " .. state.notice end
    end
    fail(why)
  end
  C_Timer.After(0.5, function() check(1) end)
  return true
end

---------------------------------------------------------------------------
-- server replies
---------------------------------------------------------------------------
local f = CreateFrame("Frame")
for _, ev in ipairs({ "AUCTION_HOUSE_AUCTION_CREATED", "AUCTION_HOUSE_POST_ERROR", "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED",
    "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED", "UI_ERROR_MESSAGE",
    "ADDON_ACTION_BLOCKED", "ADDON_ACTION_FORBIDDEN", "AUCTION_HOUSE_CLOSED" }) do
  pcall(f.RegisterEvent, f, ev)
end
f:SetScript("OnEvent", function(_, event, a1, a2)
  if state.step == "posting" and event ~= "UI_ERROR_MESSAGE" then log("event " .. event .. " " .. tostring(a1)) end
  if event == "AUCTION_HOUSE_AUCTION_CREATED" then
    if state.step == "posting" then
      done()
    end
  elseif event == "AUCTION_HOUSE_POST_ERROR" then
    if state.step == "posting" then fail("The game refused the post. Nothing was posted.") end
  elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_DROPPED" then
    -- the request never reached the server; nothing was posted and it is safe to try again
    if state.step == "posting" then fail("The auction house was too busy and dropped the request. Nothing was posted; try again in a moment.") end
  elseif event == "AUCTION_HOUSE_THROTTLED_MESSAGE_RESPONSE_RECEIVED" then
    log("throttled response received")
  elseif event == "UI_ERROR_MESSAGE" then
    local msg = a2 or a1
    if P.capturing and type(msg) == "string" then P.captureError = msg end
    if state.step == "posting" and type(msg) == "string" then
      state.notice = msg
      log("error while posting: " .. msg)
      notify()
    end
  elseif event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
    if a1 == (ns.name or "Midas") and state.step == "posting" then
      fail(("The game blocked this call (%s). Details are in MidasDB.postLog."):format(tostring(a2)))
    end
  elseif event == "AUCTION_HOUSE_CLOSED" then
    if P.Busy() then P.Reset() end
  end
end)
