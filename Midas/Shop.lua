local _, ns = ...

-- Purchases. This spends gold, so it is a strict state machine with a mandatory confirmation step:
--   idle -> quoting -> confirm -> buying -> done | failed        (stackable "commodity" items, bought by quantity)
--   idle -> confirm -> buying -> done                            (single auctions, bought by auction id)
-- StartCommoditiesPurchase / ConfirmCommoditiesPurchase / PlaceBid are hardware-event protected, so they
-- must be called straight from a button click, never from a timer, and BEFORE any other work in the handler
-- (verified in game: doing UI updates first got the call blocked). Nothing here buys without Confirm().
local S = {}
ns.Shop = S

-- Recent Shopping filters (MidasDB.shopHistory, newest first), offered as suggestions under the filter box.
S.HISTORY_MAX = 15
function S.Remember(text)
  text = (text or ""):match("^%s*(.-)%s*$")
  if text == "" then return end
  local h = MidasDB.shopHistory or {}
  MidasDB.shopHistory = h
  for i = #h, 1, -1 do
    if h[i]:lower() == text:lower() then table.remove(h, i) end
  end
  table.insert(h, 1, text)
  while #h > S.HISTORY_MAX do table.remove(h) end
end

-- Recent filters matching what's typed: those starting with it first, then those containing it; newest first
-- within each. Empty text: all of them. The text itself isn't suggested back.
function S.Recent(text, max)
  text = ((text or ""):match("^%s*(.-)%s*$")):lower()
  local starts, contains = {}, {}
  for _, h in ipairs(MidasDB.shopHistory or {}) do
    local l = h:lower()
    if l ~= text then
      local at = l:find(text, 1, true)
      if at == 1 then starts[#starts + 1] = h elseif at then contains[#contains + 1] = h end
    end
  end
  for _, h in ipairs(contains) do starts[#starts + 1] = h end
  while #starts > (max or 8) do table.remove(starts) end
  return starts
end

local QUOTE_TIMEOUT = 8
local BUY_TIMEOUT = 10

local state = { step = "idle" }
S.state = state
local token = 0

local function log(msg)
  MidasDB.shopLog = MidasDB.shopLog or {}
  table.insert(MidasDB.shopLog, (date and date("%H:%M:%S ") or "") .. msg)
  while #MidasDB.shopLog > 40 do table.remove(MidasDB.shopLog, 1) end
end

local function notify() if S.OnChange then S.OnChange(state) end end

-- What buying `qty` units would cost from the listings we last saw: they are sorted cheapest first and the
-- purchase fills from the lowest price upward. nil when our (top 15) listings can't cover the quantity.
function S.LadderCost(listings, qty)
  local sorted = {}
  for i, l in ipairs(listings or {}) do sorted[i] = l end
  table.sort(sorted, function(a, b) return a.p < b.p end)
  local remaining, cost = qty, 0
  for _, l in ipairs(sorted) do
    if remaining <= 0 then break end
    local take = math.min(remaining, l.q or 1)
    cost = cost + take * l.p
    remaining = remaining - take
  end
  if remaining > 0 then return nil end
  return cost
end

local function set(fields)
  for k in pairs(state) do state[k] = nil end
  state.step = "idle"
  for k, v in pairs(fields or {}) do state[k] = v end
  notify()
end

function S.Reset() token = token + 1; set({}) end

function S.Busy() return state.step == "quoting" or state.step == "confirm" or state.step == "buying" end

local function fail(msg)
  log("FAILED: " .. msg)
  token = token + 1
  set({ step = "failed", message = msg, id = state.id, name = state.name, kind = state.kind, qty = state.qty, total = state.total })
end

-- Step 1 (stackable items): ask the server for a price quote for `qty` units.
function S.BuyCommodity(itemID, qty, name, expectedTotal)
  if S.Busy() then return false, "A purchase is already in progress." end
  qty = math.floor(tonumber(qty) or 0)
  if qty < 1 then return false, "Enter a quantity of at least 1." end
  if not ns.IsAHOpen() then return false, "Open the auction house first." end
  if not (C_AuctionHouse.StartCommoditiesPurchase and C_AuctionHouse.ConfirmCommoditiesPurchase) then
    return false, "This client has no commodity purchase calls."
  end
  token = token + 1
  local tok = token
  -- The protected call comes FIRST, before any state or interface updates: the game only honours it as the
  -- direct result of a real click, so nothing else may run in between.
  C_AuctionHouse.StartCommoditiesPurchase(itemID, qty)
  set({ step = "quoting", kind = "commodity", id = itemID, qty = qty, name = name, expectedTotal = expectedTotal })
  log(("quote requested: item %s x%d (expected total %s)"):format(tostring(itemID), qty, tostring(expectedTotal)))
  C_Timer.After(QUOTE_TIMEOUT, function()
    if tok == token and state.step == "quoting" then fail("No price quote received. Refresh the listings and try again.") end
  end)
  return true
end

-- Step 1 (single auctions): go straight to the confirmation for one listing.
function S.BuyAuction(auctionID, buyout, itemID, name)
  if S.Busy() then return false, "A purchase is already in progress." end
  if not auctionID or not buyout or buyout <= 0 then return false, "That listing can't be bought." end
  if not ns.IsAHOpen() then return false, "Open the auction house first." end
  if not C_AuctionHouse.PlaceBid then return false, "This client has no PlaceBid call." end
  token = token + 1
  set({ step = "confirm", kind = "item", id = itemID, qty = 1, name = name, auctionID = auctionID, total = buyout, unit = buyout })
  return true
end

-- Step 2: the user has seen the final price and clicked Confirm.
function S.Confirm(force)
  if state.step ~= "confirm" then return false end
  if state.warn and not force then
    state.notice = ("The quoted price is %d%% above what the listings showed. Hold Shift and click Confirm to buy anyway, or Cancel."):format(math.floor(state.over + 0.5))
    log("confirm blocked by price guard (" .. state.notice .. ")")
    notify()
    return false
  end
  state.notice = nil
  if GetMoney and state.total and GetMoney() < state.total then
    fail("Not enough gold for this purchase.")
    return false
  end
  token = token + 1
  local tok = token
  state.step = "buying"
  log(("confirmed: item %s x%d total %s%s"):format(tostring(state.id), state.qty or 1, tostring(state.total), force and " (forced)" or ""))
  notify()
  if state.kind == "commodity" then
    C_AuctionHouse.ConfirmCommoditiesPurchase(state.id, state.qty)   -- inside the click handler
    C_Timer.After(BUY_TIMEOUT, function()
      if tok == token and state.step == "buying" then
        fail("No confirmation received. Check your bags and the auction house before retrying.")
        state.maybeBought = true   -- if the server's success arrives late we still report it
      end
    end)
  else
    C_AuctionHouse.PlaceBid(state.auctionID, state.total)             -- buyout = bid at the buyout price
    C_Timer.After(2, function()   -- single-auction purchases report no clear success event we rely on
      if tok == token and state.step == "buying" then
        token = token + 1
        -- no success event to rely on for single items: recorded as unsure
        if ns.Ledger then pcall(ns.Ledger.Bought, state.id, state.name, 1, state.total, true) end
        set({ step = "done", kind = "item", id = state.id, name = state.name,
              message = ("Purchase sent for %s. Verify in your bags/mail."):format(state.name or "the item") })
      end
    end)
  end
  return true
end

function S.Cancel()
  if state.step == "confirm" and state.kind == "commodity" and C_AuctionHouse.CancelCommoditiesPurchase then
    C_AuctionHouse.CancelCommoditiesPurchase(state.id)
  end
  if state.step == "buying" then return false end   -- already submitted; wait for the result
  S.Reset()
  return true
end

---------------------------------------------------------------------------
-- server replies
---------------------------------------------------------------------------
local f = CreateFrame("Frame")
for _, ev in ipairs({ "COMMODITY_PRICE_UPDATED", "COMMODITY_PRICE_UNAVAILABLE", "COMMODITY_PURCHASE_SUCCEEDED",
    "COMMODITY_PURCHASE_FAILED", "AUCTION_HOUSE_CLOSED" }) do
  pcall(f.RegisterEvent, f, ev)
end
pcall(f.RegisterEvent, f, "UI_ERROR_MESSAGE")
pcall(f.RegisterEvent, f, "ADDON_ACTION_BLOCKED")
pcall(f.RegisterEvent, f, "ADDON_ACTION_FORBIDDEN")
f:SetScript("OnEvent", function(_, event, a1, a2)
  if event ~= "UI_ERROR_MESSAGE" or S.Busy() then log(("event %s %s %s"):format(event, tostring(a1), tostring(a2))) end
  if event == "COMMODITY_PRICE_UPDATED" then S.lastQuote = { unit = a1, total = a2 }
  elseif event == "COMMODITY_PRICE_UNAVAILABLE" then S.lastUnavailable = true
  elseif (event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN") and a1 == (ns.name or "Midas") then
    S.lastBlocked = a2
  end
  if event == "ADDON_ACTION_BLOCKED" or event == "ADDON_ACTION_FORBIDDEN" then
    -- The game refused one of our calls (a1 = addon, a2 = function). Not something code can work around.
    if a1 == (ns.name or "Midas") and S.Busy() then
      S.blocked = a2
      fail(("The game blocked this purchase call (%s). Another addon may be interfering; details are in MidasDB.shopLog. You can still buy in Blizzard's Buy tab."):format(tostring(a2)))
    end
  elseif event == "AUCTION_HOUSE_CLOSED" then
    if S.Busy() then S.Reset() end
  elseif event == "UI_ERROR_MESSAGE" then
    -- the game's own red error text while we are mid-purchase: show it instead of guessing
    local msg = a2 or a1
    if type(msg) == "string" then
      if state.step == "quoting" then
        fail("The game said: " .. msg)                 -- nothing has been committed yet
      elseif state.step == "buying" then
        state.notice = "The game said: " .. msg        -- the purchase may still complete; do not call it failed
        log("error while buying (not treated as failure): " .. msg)
        notify()
      end
    end
  elseif event == "COMMODITY_PRICE_UPDATED" then
    -- a1 = unit price, a2 = total price (also fires if the price moves while waiting on Confirm)
    if state.kind == "commodity" and (state.step == "quoting" or state.step == "confirm") then
      local changed = state.step == "confirm" and state.total and a2 ~= state.total
      state.step, state.unit, state.total = "confirm", a1, a2
      if changed then state.priceChanged = true end
      -- price guard: how far above the listings we saw is this quote?
      state.warn, state.over, state.notice = false, nil, nil
      local guard = (ns.S and ns.S("priceGuard")) or 0
      if state.expectedTotal and state.expectedTotal > 0 and a2 and guard > 0 then
        state.over = (a2 / state.expectedTotal - 1) * 100
        state.warn = state.over > guard
      end
      notify()
    end
  elseif event == "COMMODITY_PRICE_UNAVAILABLE" then
    if state.kind == "commodity" and (state.step == "quoting" or state.step == "confirm") then
      fail("The price is no longer available (listings changed). Refreshing the listings; try again.")
    end
  elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
    if state.kind == "commodity" and (state.step == "buying" or (state.step == "failed" and state.maybeBought)) then
      token = token + 1
      log("purchase succeeded")
      if ns.Ledger then pcall(ns.Ledger.Bought, state.id, state.name, state.qty, state.total) end
      set({ step = "done", kind = "commodity", id = state.id, name = state.name, qty = state.qty, total = state.total,
            message = ("Bought %d x %s."):format(state.qty or 0, state.name or "item") })
    end
  elseif event == "COMMODITY_PURCHASE_FAILED" then
    if state.kind == "commodity" and state.step == "buying" then
      fail("The purchase failed. Nothing was bought; check the auction house. Refreshing the listings.")
    end
  end
end)
