local _, ns = ...

-- Purchases. This spends gold, so it is a strict state machine with a mandatory confirmation step:
--   idle -> quoting -> confirm -> buying -> done | failed        (stackable "commodity" items, bought by quantity)
--   idle -> confirm -> buying -> done                            (single auctions, bought by auction id)
-- StartCommoditiesPurchase / ConfirmCommoditiesPurchase / PlaceBid are hardware-event protected, so they
-- must be called straight from a button click, never from a timer. Nothing here buys without Confirm().
local S = {}
ns.Shop = S

local QUOTE_TIMEOUT = 8
local BUY_TIMEOUT = 10

local state = { step = "idle" }
S.state = state
local token = 0

local function notify() if S.OnChange then S.OnChange(state) end end

local function set(fields)
  for k in pairs(state) do state[k] = nil end
  state.step = "idle"
  for k, v in pairs(fields or {}) do state[k] = v end
  notify()
end

function S.Reset() token = token + 1; set({}) end

function S.Busy() return state.step == "quoting" or state.step == "confirm" or state.step == "buying" end

local function fail(msg)
  token = token + 1
  set({ step = "failed", message = msg, id = state.id, name = state.name, kind = state.kind })
end

-- Step 1 (stackable items): ask the server for a price quote for `qty` units.
function S.BuyCommodity(itemID, qty, name)
  if S.Busy() then return false, "A purchase is already in progress." end
  qty = math.floor(tonumber(qty) or 0)
  if qty < 1 then return false, "Enter a quantity of at least 1." end
  if not ns.IsAHOpen() then return false, "Open the auction house first." end
  if not (C_AuctionHouse.StartCommoditiesPurchase and C_AuctionHouse.ConfirmCommoditiesPurchase) then
    return false, "This client has no commodity purchase calls."
  end
  token = token + 1
  local tok = token
  set({ step = "quoting", kind = "commodity", id = itemID, qty = qty, name = name })
  C_AuctionHouse.StartCommoditiesPurchase(itemID, qty)   -- must be inside the click handler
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
function S.Confirm()
  if state.step ~= "confirm" then return false end
  if GetMoney and state.total and GetMoney() < state.total then
    fail("Not enough gold for this purchase.")
    return false
  end
  token = token + 1
  local tok = token
  state.step = "buying"
  notify()
  if state.kind == "commodity" then
    C_AuctionHouse.ConfirmCommoditiesPurchase(state.id, state.qty)   -- inside the click handler
    C_Timer.After(BUY_TIMEOUT, function()
      if tok == token and state.step == "buying" then
        fail("No confirmation received. Check your bags and the auction house before retrying.")
      end
    end)
  else
    C_AuctionHouse.PlaceBid(state.auctionID, state.total)             -- buyout = bid at the buyout price
    C_Timer.After(2, function()   -- single-auction purchases report no clear success event we rely on
      if tok == token and state.step == "buying" then
        token = token + 1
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
f:SetScript("OnEvent", function(_, event, a1, a2)
  if event == "AUCTION_HOUSE_CLOSED" then
    if S.Busy() then S.Reset() end
  elseif event == "COMMODITY_PRICE_UPDATED" then
    -- a1 = unit price, a2 = total price (also fires if the price moves while waiting on Confirm)
    if state.kind == "commodity" and (state.step == "quoting" or state.step == "confirm") then
      local changed = state.step == "confirm" and state.total and a2 ~= state.total
      state.step, state.unit, state.total = "confirm", a1, a2
      if changed then state.priceChanged = true end
      notify()
    end
  elseif event == "COMMODITY_PRICE_UNAVAILABLE" then
    if state.kind == "commodity" and (state.step == "quoting" or state.step == "confirm") then
      fail("The price is no longer available (listings changed). Refresh and try again.")
    end
  elseif event == "COMMODITY_PURCHASE_SUCCEEDED" then
    if state.kind == "commodity" and state.step == "buying" then
      token = token + 1
      set({ step = "done", kind = "commodity", id = state.id, name = state.name, qty = state.qty, total = state.total,
            message = ("Bought %d x %s."):format(state.qty or 0, state.name or "item") })
    end
  elseif event == "COMMODITY_PURCHASE_FAILED" then
    if state.kind == "commodity" and state.step == "buying" then
      fail("The purchase failed. Nothing was bought; check the auction house.")
    end
  end
end)
