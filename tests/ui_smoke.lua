-- Run with: lua5.1 tests/ui_smoke.lua   (from the repo root)
-- Loads every addon file in TOC order against a permissive stand-in for the WoW API, then builds every tab
-- and fires the main button handlers. This finds nil calls, bad load order and typos; it cannot judge layout
-- by itself, but it records every anchor and size so tools/layout_report.lua can look for overlaps.
local errors = {}
local function note(where, err) errors[#errors + 1] = where .. ": " .. tostring(err) end

local allFonts = {}   -- every font string, for tools/layout_report.lua
local function newFrame()
  local f = { _scripts = {}, _shown = true, _text = "" }
  return setmetatable(f, { __index = function(t, k)
    local fn
    if k == "SetScript" then fn = function(self, name, h) self._scripts[name] = h end
    elseif k == "GetScript" then fn = function(self, name) return self._scripts[name] end
    elseif k == "HookScript" then fn = function(self, name, h) self._scripts[name] = h end
    elseif k == "SetText" then fn = function(self, s)
      self._text = s
      local h = self._scripts.OnTextChanged   -- real edit boxes fire this when their text is set
      if h then h(self, false) end
    end
    elseif k == "GetText" then fn = function(self) return self._text end
    elseif k == "Show" then fn = function(self) self._shown = true end
    elseif k == "Hide" then fn = function(self) self._shown = false end
    elseif k == "SetShown" then fn = function(self, v) self._shown = v and true or false end
    elseif k == "IsShown" then fn = function(self) return self._shown end
    elseif k == "CreateTexture" or k == "CreateFontString" then fn = function(self, _, _, template)
      local c = newFrame()
      c._parent, c._kind, c._template = self, (k == "CreateFontString") and "font" or "texture", template
      if k == "CreateFontString" then allFonts[#allFonts + 1] = c end
      return c
    end
    -- layout, recorded for tools/layout_report.lua (nothing here checks it)
    elseif k == "SetPoint" then fn = function(self, point, a, b, c, d)
      if not rawget(self, "_points") then rawset(self, "_points", {}) end
      if type(a) == "number" or a == nil then
        self._points[#self._points + 1] = { point = point, x = a or 0, y = b or 0 }
      elseif type(b) == "number" or b == nil then   -- (point, relativeTo, x, y)
        self._points[#self._points + 1] = { point = point, rel = a, relPoint = point, x = b or 0, y = c or 0 }
      else
        self._points[#self._points + 1] = { point = point, rel = a, relPoint = b, x = c or 0, y = d or 0 }
      end
    end
    elseif k == "ClearAllPoints" then fn = function(self) self._points = {}; self._all = nil end
    elseif k == "SetAllPoints" then fn = function(self, rel) self._all = rel or true end
    elseif k == "SetWidth" then fn = function(self, w) self._w = w end
    elseif k == "SetHeight" then fn = function(self, h) self._h = h end
    elseif k == "SetSize" then fn = function(self, w, h) self._w, self._h = w, h end
    elseif k == "SetWordWrap" then fn = function(self, v) self._wrap = v end
    elseif k == "GetParent" then fn = function(self) return self._parent or newFrame() end
    elseif k == "SetParent" then fn = function(self, p) self._parent = p end
    elseif k == "GetNumPoints" then fn = function() return 0 end
    elseif k == "GetChecked" then fn = function() return false end
    elseif k == "SetEnabled" then fn = function(self, v) self._disabled = not v end
    elseif k == "Enable" then fn = function(self) self._disabled = false end
    elseif k == "Disable" then fn = function(self) self._disabled = true end
    elseif k == "IsEnabled" then fn = function(self) return self._disabled == false end   -- false until enabled
    elseif k == "GetFrameStrata" then fn = function() return "MEDIUM" end
    elseif k == "GetFrameLevel" then fn = function() return 1 end
    elseif k:sub(1, 1) == "_" then return nil   -- recorded fields only, never a stub
    elseif k:sub(1, 3) == "Get" then fn = function() return 100 end
    else fn = function() end end
    rawset(t, k, fn)
    return fn
  end })
end

local allFrames = {}
_G.CreateFrame = function(kind, _, parent, template)
  local f = newFrame()
  f._kind, f._parent, f._template = kind, parent, template
  allFrames[#allFrames + 1] = f
  return f
end
_G.UIParent = newFrame()
_G.AuctionHouseFrame = newFrame()   -- shown: tabs that live on the AH dock onto it
_G.CreateFont = function(name) local f = newFrame(); _G[name] = f; return f end
_G.GameTooltip, _G.ItemRefTooltip = newFrame(), newFrame()
_G.UISpecialFrames, _G.SlashCmdList = {}, {}
_G.tinsert = table.insert
_G.time = os.time
_G.date = os.date
_G.GetTime = function() return os.clock() end
_G.GetMoney = function() return 10000000 end
_G.print = function() end
_G.hooksecurefunc = function() end
_G.IsShiftKeyDown = function() return false end
_G.GetBuildInfo = function() return "1.60.1", "71139", "Nov 24 2026", 16001 end
_G.GetRealmName = function() return "" end
_G.GetNormalizedRealmName = function() return "" end
_G.GetRealZoneText = function() return "Stormwind City" end
_G.GetSubZoneText = function() return "Trade District" end
_G.UnitGUID = function(u) return u == "player" and "Player-6933-0ABC" or "Creature-0-17537-0-1-15659-ABC" end
_G.UnitFactionGroup = function() return "Alliance" end
_G.WOW_PROJECT_ID = 18
_G.Enum = { AuctionHouseSortOrder = { Price = 0 }, AuctionHouseFilter = { ExactMatch = 5 } }
local timers = {}
_G.C_Timer = { After = function(d, fn) timers[#timers + 1] = fn end }
_G.C_AddOns = { IsAddOnLoaded = function() return false end }
local classes = { [10] = { "Trade Goods", "Herb", 7, 9 }, [11] = { "Trade Goods", "Herb", 7, 9 }, [20] = { "Consumable", "Flask", 0, 3 } }
_G.C_Item = {
  GetItemInfoInstant = function(id) local c = classes[id]; if not c then return nil end; return id, c[1], c[2], "", 0, c[3], c[4] end,
  GetItemIconByID = function() return 134400 end,
  GetItemNameByID = function(id) return ({ [10] = "Peacebloom", [11] = "Silverleaf", [20] = "Flask of Titans" })[id] end,
  RequestLoadItemDataByID = function() end,
  -- name, link, quality, ilvl, minLevel, type, subtype, stackCount, equipLoc, texture, sellPrice
  GetItemInfo = function(id) if id == 10 then return "Peacebloom", "", 1, 1, 1, "", "", 200, "", 0, 30 end end,
}
local bagStack = 30
_G.C_Container = { GetContainerNumSlots = function(b) return b == 0 and 2 or 0 end,
  GetContainerItemInfo = function(b, s)
    if s == 1 then return bagStack > 0 and { itemID = 10, stackCount = bagStack } or nil end
    return ({ [2] = { itemID = 20, stackCount = 1 } })[s]
  end }
_G.C_AuctionHouse = setmetatable({
  IsThrottledMessageSystemReady = function() return true end,
  GetOwnedAuctions = function() return { { auctionID = 1, itemKey = { itemID = 10 }, quantity = 5, buyoutAmount = 500, itemLink = "[Peacebloom]" } } end,
  HasFullBrowseResults = function() return true end,
  GetBrowseResults = function() return {} end,
  MakeItemKey = function(id) return { itemID = id } end,
}, { __index = function() return function() end end })
_G.MidasDB = {}
_G.ItemLocation = { CreateFromBagAndSlot = function(_, bag, slot) return { bag = bag, slot = slot } end }
_G.C_GameRules = { GetActiveGameMode = function() return 1 end }

local ns = {}
-- load in TOC order
local order = {}
for line in io.lines("Midas/Midas.toc") do
  if line:match("%.lua%s*$") then order[#order + 1] = line:match("^%s*(.-)%s*$") end
end
for _, file in ipairs(order) do
  local chunk, err = loadfile("Midas/" .. file)
  if not chunk then note("parse " .. file, err) else
    local ok, e = pcall(chunk, "Midas", ns)
    if not ok then note("load " .. file, e) end
  end
end

-- realistic saved data
local now = os.time()
MidasDB.serverID = "6933"
MidasDB.prices = { ["6933|1|Alliance"] = {
  [10] = { m = 480, q = 300, t = now, h = { 500, 480 } },
  [11] = { m = 1500, q = 40, t = now - 3600, h = { 1500 } },
  [20] = { m = 1100000, q = 0, t = now - 90000, h = { 1200000 } },
} }
MidasDB.activeAH = "6933|1|Alliance"
MidasDB.listings = { ["6933|1|Alliance"] = { [10] = { t = now, k = "commodity", l = { { p = 480, q = 20, o = "Alice" }, { p = 500, q = 50, o = "Bob" } } } } }
ns.Groups.Create("Herbs")
ns.Groups.AddItems(ns.Groups.Get("Herbs"), { 10, 11 })
ns.Groups.AddQuery(ns.Groups.Get("Herbs"), "t:flask")

local function try(where, fn, ...)
  local ok, e = pcall(fn, ...)
  if not ok then note(where, e) end
  return ok
end

-- build the window and every tab, twice (second time exercises refresh paths with the frames already built)
try("UI.Toggle", ns.UI.Toggle)
for round = 1, 2 do
  for _, key in ipairs(ns.UI.order) do try("select " .. key .. " #" .. round, ns.UI.Select, key) end
end

-- slash commands
local cmd = _G.SlashCmdList.MIDAS
for _, c in ipairs({ "", "help", "ah", "price 10", "price item:11", "debug", "debug", "chars", "probe" }) do try("/midas " .. c, cmd, c) end
if not (MidasDB.chars and MidasDB.chars["Player-6933-0ABC"] and MidasDB.chars["Player-6933-0ABC"].bags[10] == 30) then
  note("/midas chars", "did not record the character's bags")
end
if not (MidasDB.probe and MidasDB.probe.constants) then note("/midas probe", "did not record the container constants") end

-- exercise button handlers on every built panel frame
local function clickAll(frame, where, depth)
  if depth > 6 then return end
  for k, v in pairs(frame) do
    if type(v) == "table" and v._scripts then
      local h = v._scripts.OnClick
      if h then try(where .. "." .. tostring(k) .. ":OnClick", h, v, "LeftButton") end
    end
  end
end
for key, p in pairs(ns.UI.panels) do if p.frame then clickAll(p.frame, key, 0) end end

-- scanner / live search entry points with the AH "closed" (must refuse politely, not crash)
try("StartScan closed", ns.StartScan)
try("StartQuickScan closed", ns.StartQuickScan)
try("Live.Start closed", ns.Live.Start, { 10 }, "fast")
try("Shop.BuyCommodity closed", ns.Shop.BuyCommodity, 10, 1, "x")
try("tooltip data", function() return ns.LookupItem(10) end)
try("timers", function() for _, fn in ipairs(timers) do fn() end end)


---------------------------------------------------------------------------
-- End-to-end shopping scenario: group -> live search -> select item -> listings -> buy -> confirm
---------------------------------------------------------------------------
local clock, queue = 0, {}
_G.GetTime = function() return clock end
_G.C_Timer = { After = function(d, fn) queue[#queue + 1] = { at = clock + d, fn = fn } end }
local function pump(untilT)
  while true do
    local bi, best
    for i, t in ipairs(queue) do if not best or t.at < best.at then bi, best = i, t end end
    if not best or best.at > untilT then break end
    table.remove(queue, bi); clock = best.at; try("timer", best.fn)
  end
  clock = untilT
end
local function fire(ev, ...)
  for _, f in ipairs(allFrames) do
    local h = f._scripts and f._scripts.OnEvent
    if h then try("event " .. ev, h, f, ev, ...) end
  end
end
local expect = {}
local function check(name, cond) if not cond then note("scenario", "FAILED: " .. name) end end

ns.IsAHOpen = function() return true end
local API = _G.C_AuctionHouse
local searches, browseCalls, purchases = {}, 0, {}
local perItem = {
  [10] = { { unitPrice = 480, quantity = 20, ownerName = "Alice" }, { unitPrice = 500, quantity = 50, ownerName = "Bob" } },
  [11] = { { unitPrice = 1500, quantity = 40, ownerName = "Carol" } },
  [20] = {},   -- genuinely sold out
}
API.SendBrowseQuery = function() browseCalls = browseCalls + 1 end
API.SendSearchQuery = function(key)
  searches[#searches + 1] = key.itemID
  C_Timer.After(0.3, function() fire("COMMODITY_SEARCH_RESULTS_UPDATED", key.itemID) end)
end
API.GetNumCommoditySearchResults = function(id) return #(perItem[id] or {}) end
API.GetCommoditySearchResultInfo = function(id, i) return perItem[id][i] end
API.GetCommoditySearchResultsQuantity = function(id) local n = 0; for _, l in ipairs(perItem[id] or {}) do n = n + l.quantity end return n end
local quoteMult, quoteUnavailable = 1, false
API.StartCommoditiesPurchase = function(id, qty)
  purchases[#purchases + 1] = "start:" .. id .. ":" .. qty
  C_Timer.After(0.2, function()
    if quoteUnavailable then fire("COMMODITY_PRICE_UNAVAILABLE") else fire("COMMODITY_PRICE_UPDATED", 480 * quoteMult, 480 * qty * quoteMult) end
  end)
end
API.ConfirmCommoditiesPurchase = function(id, qty)
  purchases[#purchases + 1] = "confirm:" .. id .. ":" .. qty
  C_Timer.After(0.2, function() fire("COMMODITY_PURCHASE_SUCCEEDED") end)
end

local sp = ns.ShoppingPanel
try("shopping tab open", ns.UI.Select, "shopping")
check("shopping panel exposed and built", sp and sp.searchBtn and sp.llist and sp.ilist)
if sp and sp.searchBtn then
  sp.source = ns.Groups.Get("Herbs")
  sp.filterBox:SetText("")
  try("click Search", sp.searchBtn._scripts.OnClick, sp.searchBtn)
  pump(clock + 60)
  check("search resolved the 3 group items", #sp.ids == 3)
  check("search used per-item listing queries, never browse-by-name", #searches == 3 and browseCalls == 0)
  check("the first item is picked: its 2 listings on the right", sp.selItem == 10 and #sp.listings == 2
    and sp.listings[1].id == 10 and sp.listings[2].id == 10)
  check("left list = the 3 items, no All items row", #sp.items == 3 and not sp.items[1].all)
  check("sold-out item flagged, items with listings are not", sp.items[3].searched and sp.items[3].count == 0
    and sp.items[1].count == 2 and sp.items[2].count == 1)
  local rec = MidasDB.prices["6933|1|Alliance"]
  check("items with listings keep real quantities (no false sold out)", rec[10].q == 70 and rec[11].q == 40)
  check("genuinely empty item recorded as sold out", rec[20].q == 0)

  -- clicking an item shows its listings and does NOT search again
  local before = #searches
  local function itemRowFor(id)
    for _, row in ipairs(sp.ilist.rows) do local d = rawget(row, "data"); if d and d.id == id then return row end end
  end
  local itemRow = itemRowFor(11)
  check("item row exists", itemRow ~= nil)
  if itemRow then try("click item row", itemRow._scripts.OnClick, itemRow) end
  pump(clock + 30)
  check("clicking an item shows its 1 listing", #sp.listings == 1 and sp.listings[1].id == 11)
  check("clicking an item did not trigger a search", #searches == before)
  local soldRow = itemRowFor(20)
  if soldRow then try("click the sold-out item", soldRow._scripts.OnClick, soldRow) end
  check("a sold-out item says so", #sp.listings == 0 and sp.noListings._shown and sp.noListings:GetText():find("sold out", 1, true))
  if itemRowFor(10) then try("back to Peacebloom", itemRowFor(10)._scripts.OnClick, itemRowFor(10)) end
  check("back on Peacebloom's 2 listings", #sp.listings == 2)

  -- select a Peacebloom listing, buy 5: Buy -> quote -> Confirm -> success
  local lrow
  for _, row in ipairs(sp.llist.rows) do local d = rawget(row, "listing"); if d and d.id == 10 and not lrow then lrow = row end end
  if lrow then try("click listing row", lrow._scripts.OnClick, lrow) end
  check("listing selected", sp.selListing and sp.selListing.id == 10)

  -- buying is ON by default; switching it off must hide Buy and make every purchase path inert
  check("buying is on by default", ns.S("enableBuying") == true)
  ns.SetS("enableBuying", false)
  try("re-select listing (buying off)", lrow._scripts.OnClick, lrow)
  check("off: Buy button hidden, 'Close Midas view' shown", sp.buyBtn._shown == false and sp.gotoBtn._shown == true)
  check("off: guidance names the item", sp.buyText:GetText():find("Blizzard's Buy tab", 1, true) and sp.buyText:GetText():find("Peacebloom", 1, true))
  try("force-click hidden Buy", sp.buyBtn._scripts.OnClick, sp.buyBtn)
  try("force-click hidden Confirm", sp.confirmBtn._scripts.OnClick, sp.confirmBtn)
  check("off: no purchase API is ever called", #purchases == 0)

  -- switch it back on and exercise the purchase flow
  ns.SetS("enableBuying", true)
  try("re-select listing", lrow._scripts.OnClick, lrow)
  check("Buy button appears when enabled", sp.buyBtn._shown == true and sp.gotoBtn._shown == false)
  sp.qtyBox:SetText("5")
  try("click Buy", sp.buyBtn._scripts.OnClick, sp.buyBtn)
  check("Buy only requested a quote", #purchases == 1 and purchases[1] == "start:10:5")
  pump(clock + 1)
  check("confirm step shows quantity, item and total", sp.buyText:GetText():find("Confirm: 5 x Peacebloom", 1, true) ~= nil)
  check("nothing bought before Confirm", #purchases == 1)
  try("click Confirm", sp.confirmBtn._scripts.OnClick, sp.confirmBtn)
  pump(clock + 1)
  check("confirm bought exactly the quoted amount", purchases[2] == "confirm:10:5")
  check("success message shown", sp.buyText:GetText():find("Bought 5 x Peacebloom", 1, true) ~= nil)
  do
    local led = MidasDB.ledger and MidasDB.ledger["Player-6933-0ABC"] or {}
    local last = led[#led]
    check("a confirmed purchase goes in the ledger", last and last.k == "buy" and last.id == 10 and last.q == 5 and last.tot ~= nil)
  end
  local before2 = #searches
  pump(clock + 5)   -- after a purchase only the bought item is re-fetched
  check("after buying, only that item is refreshed", #searches == before2 + 1 and searches[#searches] == 10)

  -- price guard: the server quotes 2x what the listings implied
  local function pickListing()
    sp.selListing = nil
    for _, row in ipairs(sp.llist.rows) do
      local d = rawget(row, "listing")
      if d and d.id == 10 and not sp.selListing then try("select listing", row._scripts.OnClick, row) end
    end
  end
  pickListing()
  quoteMult = 2
  _G.IsShiftKeyDown = function() return false end
  sp.qtyBox:SetText("5")
  local nBefore = #purchases
  sp.cancelBtn._scripts.OnClick(sp.cancelBtn)   -- dismiss the previous "Bought" message
  try("click Buy (guard)", sp.buyBtn._scripts.OnClick, sp.buyBtn)
  pump(clock + 1)
  check("guarded quote shows the warning", sp.buyText:GetText():find("above the listings you saw", 1, true) ~= nil)
  check("Confirm button says to hold Shift", sp.confirmBtn:GetText():find("Shift", 1, true) ~= nil)
  try("plain click Confirm", sp.confirmBtn._scripts.OnClick, sp.confirmBtn)
  check("plain click on a guarded purchase buys nothing", #purchases == nBefore + 1)   -- only the quote call
  _G.IsShiftKeyDown = function() return true end
  try("shift click Confirm", sp.confirmBtn._scripts.OnClick, sp.confirmBtn)
  pump(clock + 1)
  check("shift-click confirm buys", purchases[#purchases] == "confirm:10:5")
  _G.IsShiftKeyDown = function() return false end
  quoteMult = 1
  pump(clock + 5)

  -- a quote that comes back unavailable: clear message, and the item's listings are re-fetched
  pickListing()
  quoteUnavailable = true
  local s0 = #searches
  sp.cancelBtn._scripts.OnClick(sp.cancelBtn)
  try("click Buy (unavailable)", sp.buyBtn._scripts.OnClick, sp.buyBtn)
  pump(clock + 1)
  check("unavailable quote explains itself", sp.buyText:GetText():find("no longer available", 1, true) ~= nil)
  pump(clock + 5)
  check("failed purchase refreshes that item's listings", #searches == s0 + 1 and searches[#searches] == 10)
  quoteUnavailable = false
end


---------------------------------------------------------------------------
-- End-to-end posting scenario
---------------------------------------------------------------------------
local posts, orderLog = {}, {}
local atCall = {}
local uiChanges = 0
API.GetItemKeyFromItem = function(loc) return { itemID = loc.slot == 1 and 10 or 20 } end
API.GetItemCommodityStatus = function(loc) return loc.slot == 1 and 2 or 1 end   -- takes the item LOCATION; slot 2 is a single item
API.IsSellItemValid = function(loc, display)
  if loc.slot == 2 then
    if display then fire("UI_ERROR_MESSAGE", 1, "That item can't be auctioned.") end
    return false
  end
  return true
end
local ahQueried = {}
local itemPostCalls = 0
API.PostItem = function() itemPostCalls = itemPostCalls + 1; return false end
_G.Enum.ItemCommodityStatus = { Commodity = 2, Item = 1, Unknown = 0 }
API.CalculateCommodityDeposit = function(id, dur, qty) return ({ 25, 100, 300 })[dur] * math.max(1, qty) / 10 end
API.PostCommodity = function(loc, dur, qty, unit)
  -- what the world looks like at the instant of the protected call
  atCall[#atCall + 1] = { queries = #ahQueried, state = ns.Post.state.step, dialogOpen = ns.UI._confirm and ns.UI._confirm._shown or false,
    status = ns.PostPanel and ns.PostPanel.status and ns.PostPanel.status:GetText() or "" }
  posts[#posts + 1] = { bag = loc.bag, slot = loc.slot, dur = dur, qty = qty, unit = unit }
  -- like the real client: the call returns false even though it works, and no success event is relied on;
  -- the only sign is the items leaving the bags a moment later
  C_Timer.After(0.8, function() bagStack = bagStack - qty end)
  return false
end
API.QueryOwnedAuctions = function() end

for _, name in ipairs({ "CalculateCommodityDeposit", "CalculateItemDeposit", "IsThrottledMessageSystemReady", "SendSearchQuery",
    "GetItemKeyFromItem", "GetItemCommodityStatus", "IsSellItemValid", "GetNumCommoditySearchResults" }) do
  local orig = API[name]
  if orig then API[name] = function(...) ahQueried[#ahQueried + 1] = name; return orig(...) end end
end
local pp = ns.PostPanel
try("post tab open", ns.UI.Select, "post")
check("post panel built", pp and pp.postBtn and pp.blist and pp.priceBox)
if pp and pp.postBtn then
  local peaceStack
for _, st in ipairs(pp.view) do if st.id == 10 then peaceStack = st end end
  check("bag list shows the tradable stack", peaceStack and peaceStack.count == 30 and peaceStack.bag == 0 and peaceStack.slot == 1)
  check("durations detected from deposits (1:4:12 = hours)", ns.Post.durationsKnown and ns.Post.durations[3].label == "24 hours")

  local brow
  for _, row in ipairs(pp.blist.rows) do local d = rawget(row, "stack"); if d and d.id == 10 then brow = row end end
  check("bag row exists", brow ~= nil)
  try("select bag item", brow._scripts.OnClick, brow)
  pump(clock + 30)   -- live price check completes
  check("kind detected as commodity", pp.kind == "commodity")
  check("quantity defaults to the whole stack", pp.qty == 30 and pp.qtyBox:GetText() == "30")
  check("price suggested just under the cheapest listing (480 minus the 1c default undercut)", ns.Post.ParseMoney(pp.priceBox:GetText()) == 479)
  check("no warning for a sane price", pp.warn:GetText() == "")
  check("cost block: labels and amounts are separate aligned columns with matching line counts",
    (pp.CalcText()):find("Total if all sell", 1, true) ~= nil and (pp.CalcText()):find("Deposit", 1, true) ~= nil
    and (pp.CalcText()):find("After 5% cut", 1, true) ~= nil
    and select(2, (pp.CalcText()):gsub("\n", "\n")) == select(2, select(2, pp.CalcText()):gsub("\n", "\n")))
  check("every amount sits on its own row (multi-line text showed only its first line in game)", (function()
    for i = 1, 3 do
      local r = pp.calcRows[i].r:GetText() or ""
      if r == "" or r:find("\n", 1, true) then return false end
    end
    return true
  end)())

  -- a sane post goes straight through, with the protected call first
  ahQueried = {}
  try("click Post (sane)", pp.postBtn._scripts.OnClick, pp.postBtn)
  check("post sent with the right bag slot, quantity and price", #posts == 1 and posts[1].bag == 0 and posts[1].slot == 1 and posts[1].qty == 30 and posts[1].unit == 479)
  pump(clock + 2)
  check("direct post: no game query ran between the click and the protected call", atCall[1] and atCall[1].queries == 0)
  check("direct post: call happened before any state/UI change", atCall[1] and atCall[1].state == "idle" and not atCall[1].status:find("Posting", 1, true))
  check("success shown", pp.status:GetText():find("Posted 30 x Peacebloom", 1, true) ~= nil)
  do
    local led = MidasDB.ledger and MidasDB.ledger["Player-6933-0ABC"] or {}
    local last = led[#led]
    check("a confirmed post goes in the ledger", last and last.k == "post" and last.id == 10 and last.q == 30)
  end
  local stillThirty = false
  for _, st in ipairs(pp.view) do if st.id == 10 and st.count == 30 then stillThirty = true end end
  check("bag list refreshed after posting (stack is gone)", not stillThirty)
  ns.Post.Reset()
  bagStack = 30

  -- a price below the vendor price pops a warning dialog and does NOT post until "Post anyway"
  try("reselect item", brow._scripts.OnClick, brow); pump(clock + 30)
  pp.priceBox:SetText("10c")                      -- vendor pays 30c each
  _G.ns_confirmShown = nil
  local before = #posts
  try("click Post (below vendor)", pp.postBtn._scripts.OnClick, pp.postBtn)
  local dlg = ns.UI._confirm
  check("warning dialog appears for a below-vendor price", dlg and dlg._shown == true and dlg.body:GetText():find("vendor", 1, true) ~= nil)
  check("nothing posted while the warning is open", #posts == before)
  ahQueried = {}
  try("click Post anyway", dlg.ok._scripts.OnClick, dlg.ok)
  check("Post anyway posts at that price", #posts == before + 1 and posts[#posts].unit == 10)
  check("dialog path: no game query ran between the click and the protected call", atCall[#atCall] and atCall[#atCall].queries == 0)
  check("dialog path: call happened while the dialog was still open (hide comes after)", atCall[#atCall] and atCall[#atCall].dialogOpen == true and atCall[#atCall].state == "idle")
  check("dialog hides after posting", dlg._shown == false)
  pump(clock + 2); ns.Post.Reset(); bagStack = 30

  -- way below market (but above vendor): market warning
  try("reselect item", brow._scripts.OnClick, brow); pump(clock + 30)
  pp.priceBox:SetText("200c")                     -- market is ~490; vendor 30
  local before2 = #posts
  try("click Post (way below market)", pp.postBtn._scripts.OnClick, pp.postBtn)
  check("way-below-market warning shown", ns.UI._confirm._shown == true and ns.UI._confirm.body:GetText():find("Way below market", 1, true) ~= nil)
  try("cancel the warning", ns.UI._confirm.cancel._scripts.OnClick, ns.UI._confirm.cancel)
  check("cancelling posts nothing", #posts == before2)
  pump(clock + 2)

  -- an item the game says cannot be posted (the Giant Egg situation)
  local erow
  for _, row in ipairs(pp.blist.rows) do local d = rawget(row, "stack"); if d and d.id == 20 then erow = row end end
  check("single-item row exists", erow ~= nil)
  try("select the unsellable single item", erow._scripts.OnClick, erow)
  pump(clock + 30)
  check("kind detected as a single item", pp.kind == "item")
  check("sellable check ran and kept the game's reason", pp.sellable == false and pp.sellReason == "That item can't be auctioned.")
  check("the reason is shown before any post attempt", pp.warn:GetText():find("The game says this item can't be posted", 1, true) ~= nil
    and pp.warn:GetText():find("That item can't be auctioned.", 1, true) ~= nil)
  -- even if the disabled button were somehow clicked: the refusal is reported at once with that reason
  pp.priceBox:SetText("5g")
  try("force-click Post on the unsellable item", pp.postBtn._scripts.OnClick, pp.postBtn)
  if ns.UI._confirm and ns.UI._confirm._shown then   -- the price also trips a warning; go through "Post anyway"
    try("Post anyway on the unsellable item", ns.UI._confirm.ok._scripts.OnClick, ns.UI._confirm.ok)
  end
  pump(clock + 10)
  check("unsellable item: after the wait the failure states the game's reason",
    pp.status:GetText():find("Not posted", 1, true) ~= nil and pp.status:GetText():find("That item can't be auctioned.", 1, true) ~= nil)
  check("PostItem was only called once, with no retry", itemPostCalls == 1)
  pump(clock + 10)
  check("the reason stays put afterwards", pp.status:GetText():find("That item can't be auctioned.", 1, true) ~= nil)
end

-- Craft tab: recipes recorded for this character, priced from the active AH (items 10, 11, 20 above)
MidasDB.recipes = { ["Player-6933-0ABC"] = { name = "Goldie", profs = {
  Alchemy = { list = {
    [1] = { n = "Flask", out = 20, qmin = 1, qmax = 1, learned = true, r = { { id = 10, q = 5 }, { id = 11, q = 2 } } },
    [2] = { n = "Bad Idea", out = 10, qmin = 1, qmax = 1, learned = true, r = { { id = 11, q = 1 } } },
    [3] = { n = "Mystery", out = 10, learned = true, r = { { id = 999, q = 1 } } },
    [4] = { n = "Not Known", out = 20, r = { { id = 10, q = 1 } } },
  } },
  Cooking = { list = { [9] = { n = "Snack", out = 11, learned = true, r = { { id = 10, q = 1 } } } } },
} } }
local cp = ns.CraftPanel
try("craft tab open", ns.UI.Select, "craft")
check("craft panel built", cp and cp.list and cp.summary)
if cp and cp.list then
  local order = {}
  for i, d in ipairs(cp.data) do order[i] = d.name end
  check("known recipes, best profit today first, unpriced last", table.concat(order, ",") == "Flask,Snack,Bad Idea,Mystery")
  check("summary counts recipes and today's profitable ones", cp.summary:GetText():find("4 recipes", 1, true) ~= nil
    and cp.summary:GetText():find("2 profitable today", 1, true) ~= nil)
  local row = cp.list.rows[1]
  check("first row shows its name and a green profit today", row.cells[1]:GetText() == "Flask" and row.cells[2]:GetText():find("|cff3fb27f", 1, true))
  check("the first recipe is selected and shown on the right", cp.selected == 1 and cp.detail.title:GetText() == "Flask")
  local function detailText()
    local t = {}
    for _, r in ipairs(cp.detail.rows) do t[#t + 1] = (r.l:GetText() or "") .. " | " .. (r.r:GetText() or "") end
    return table.concat(t, "\n")
  end
  check("detail lists what to buy", detailText():find("5x", 1, true) and detailText():find("2x", 1, true))
  check("detail says what to sell at and the lowest to go", detailText():find("Sell at", 1, true) and detailText():find("Don't go below", 1, true))
  try("hover a recipe (product tooltip)", row._scripts.OnEnter, row)
  try("click the losing recipe", cp.list.rows[3]._scripts.OnClick, cp.list.rows[3])
  check("clicking selects it", cp.selected == 2 and cp.detail.title:GetText() == "Bad Idea")
  check("a recipe that loses money today says so", cp.detail.warn:GetText():find("Selling now loses money", 1, true) ~= nil)
  try("click the unpriced recipe", cp.list.rows[4]._scripts.OnClick, cp.list.rows[4])
  check("an unpriced reagent is named in the warnings", cp.detail.warn:GetText():find("No price for", 1, true) ~= nil)
  check("and its row has a red warning mark", cp.list.rows[4].cells[4]:GetText():find("|cffff4444!", 1, true) ~= nil)
  try("open the profession menu", cp.profBtn._scripts.OnClick, cp.profBtn)
  cp.prof = "Cooking"; try("refresh after picking Cooking", ns.UI.Select, "craft")
  check("profession filter", #cp.data == 1 and cp.data[1].name == "Snack")
  cp.prof = nil
  local nameHead = cp.heads[1]
  check("headers are sortable", nameHead and nameHead.key == "name")
  try("a profession window recorded something: the open tab refreshes", ns.OnCraftsChanged)
end
-- Craft -> Shopping: "Shop for reagents" for 2 Flasks (5 Peacebloom + 2 item 11 each), then buy from the list
if cp and cp.list then
  ns.SetS("enableBuying", true); quoteMult = 1; quoteUnavailable = false
  ns.Shop.Reset()
  cp.prof = nil
  try("craft tab again", ns.UI.Select, "craft")
  try("select Flask", cp.list.rows[1]._scripts.OnClick, cp.list.rows[1])
  cp.detail.crafts:SetText("2")
  local before = #searches
  try("click Shop for reagents", cp.detail.shop._scripts.OnClick, cp.detail.shop)
  check("the Shopping tab opens", ns.UI.current == "shopping")
  check("with the recipe's shopping list", sp.plan and sp.plan.title == "2x Flask"
    and sp.plan.items[10].need == 10 and sp.plan.items[11].need == 4)
  check("the source says which recipe", sp.sourceBtn:GetText():find("Recipe: 2x Flask", 1, true) ~= nil)
  pump(clock + 30)
  check("it searched exactly the reagents", #searches == before + 2 and table.concat(sp.ids, ",") == "10,11")

  local function itemRow(id)
    for _, row in ipairs(sp.ilist.rows) do local d = rawget(row, "data"); if d and d.id == id then return row end end
  end
  local r10 = itemRow(10)
  check("reagent rows say how many are needed", r10 and r10.name:GetText():find("10x", 1, true) ~= nil)
  check("a lowest price under the max is green", r10 and r10.info:GetText():find("|cff3fb27f", 1, true) ~= nil)
  try("click Peacebloom", r10._scripts.OnClick, r10)
  check("the quantity box is filled with what's needed", sp.qtyBox:GetText() == "10")
  check("the list line says the need, the usual price and the break-even", sp.planLine:GetText():find("Need 10 more", 1, true) ~= nil
    and sp.planLine:GetText():find("profitable up to", 1, true) ~= nil)
  check("the header stays one short line (no list info mixed in)", not sp.sel:GetText():find("Need", 1, true))
  check("the buy line says what 10 cost now, with no warning at a good price", sp.buyText:GetText():find("10 now costs", 1, true) ~= nil
    and not sp.buyText:GetText():find("Pricier", 1, true) and not sp.buyText:GetText():find("loses money", 1, true))

  -- item 11 lists at 1500: over a usual price of 1000 but under break-even = yellow, still worth buying
  local it11 = sp.plan.items[11]
  local usual, limit = it11.max, it11.limit
  it11.max = 1000
  local r11 = itemRow(11)
  try("click item 11", r11._scripts.OnClick, r11)
  check("pricier than usual but still profitable: a yellow note, not a stop",
    sp.buyText:GetText():find("Pricier than usual", 1, true) ~= nil and sp.buyText:GetText():find("|cffe0b44a", 1, true) ~= nil)
  -- ...and over break-even = red, the craft would lose money
  it11.limit = 1200
  try("click item 11 again", r11._scripts.OnClick, r11)
  check("over break-even: a red warning that the craft loses money", sp.buyText:GetText():find("loses money", 1, true) ~= nil)
  it11.max, it11.limit = usual, limit

  -- the Craft tab shows the break-even budget too
  check("Craft detail shows the break-even budget", (function()
    for _, r in ipairs(cp.detail.rows) do if (r.l:GetText() or ""):find("Break-even", 1, true) then return true end end
  end)())

  -- a reagent the server didn't answer for (twice): says "no answer", not "no listings"
  sp.failed = { [11] = true }
  sp.selItem = 11
  local savedL = MidasDB.listings["6933|1|Alliance"][11]
  MidasDB.listings["6933|1|Alliance"][11] = nil
  try("refresh with a failed item", r11._scripts.OnClick, r11)
  check("a failed item's row says no answer", r11.info:GetText():find("no answer", 1, true) ~= nil)
  check("and the empty list explains it", sp.noListings:GetText():find("didn't answer", 1, true) ~= nil)
  MidasDB.listings["6933|1|Alliance"][11] = savedL
  sp.failed, sp.selItem = {}, nil

  -- buy the 10 Peacebloom through the usual Buy -> Confirm; it counts against the list
  try("click Peacebloom again", r10._scripts.OnClick, r10)
  local nP = #purchases
  try("click Buy", sp.buyBtn._scripts.OnClick, sp.buyBtn)
  check("Buy only asked for a quote for the needed 10", purchases[nP + 1] == "start:10:10")
  pump(clock + 1)
  try("click Confirm", sp.confirmBtn._scripts.OnClick, sp.confirmBtn)
  pump(clock + 1)
  check("bought exactly 10", purchases[nP + 2] == "confirm:10:10")
  check("the purchase counts against the list", sp.plan.items[10].bought == 10)
  check("the message says nothing more is needed", sp.buyText:GetText():find("0 more needed", 1, true) ~= nil)
  pump(clock + 5)
  r10 = itemRow(10)
  check("and the row shows it's done", r10 and r10.name:GetText():find("done", 1, true) ~= nil)

  -- choosing a group leaves the shopping list
  ns.Groups.Create("Herbs2")
  try("open the source menu", sp.sourceBtn._scripts.OnClick, sp.sourceBtn)
  local m = ns.UI._menu
  if m and m.list then
    for _, row in ipairs(m.list.rows) do
      if rawget(row, "value") and type(row.value) == "table" then try("pick a group", row._scripts.OnClick, row); break end
    end
  end
  check("picking a group clears the recipe list", sp.plan == nil and sp.sourceBtn:GetText():find("Group:", 1, true) ~= nil)
  check("picking a group lists its items before any search", #sp.ids == 3 and #sp.items == 3
    and sp.status:GetText():find("Press Search", 1, true) ~= nil)

  -- recent filters come up under the filter box; picking one searches it
  ns.Shop.Remember("peacebloom")
  sp.filterBox:SetText("pea")
  try("type in the filter", sp.filterBox._scripts.OnTextChanged, sp.filterBox, true)
  local menu = ns.UI._menu
  local pick
  for _, row in ipairs(menu.list.rows) do if rawget(row, "value") == "peacebloom" then pick = row end end
  check("a recent filter is suggested", menu._shown and pick ~= nil)
  local nS = #searches
  if pick then try("pick the suggestion", pick._scripts.OnClick, pick) end
  pump(clock + 30)
  check("picking it fills the box and searches", sp.filterBox:GetText() == "peacebloom" and #searches == nS + 1)
  sp.filterBox:SetText("")
  MidasDB.shopHistory = nil

  -- a reagent a vendor sells cheaper (Vendor.lua): costed at the vendor, not searched, named under the list
  MidasDB.vendor = { [11] = { p = 1000, s = 5, t = os.time() } }   -- item 11: AH 1500, vendor 1000 each
  try("craft tab with a vendor price", ns.UI.Select, "craft")
  try("select Flask", cp.list.rows[1]._scripts.OnClick, cp.list.rows[1])
  local flask
  for _, d in ipairs(cp.data) do if d.name == "Flask" then flask = d end end
  check("Craft costs the reagent at the vendor price", flask and flask.parts[2].source == "vendor" and flask.parts[2].each == 1000)
  check("and the detail marks it vendor", (function()
    for _, r in ipairs(cp.detail.rows) do if (r.m:GetText() or ""):find("vendor", 1, true) then return true end end
  end)())
  cp.detail.crafts:SetText("2")
  local before2 = #searches
  try("Shop for reagents with a vendor item", cp.detail.shop._scripts.OnClick, cp.detail.shop)
  pump(clock + 30)
  check("only the AH reagent is searched", #searches == before2 + 1 and table.concat(sp.ids, ",") == "10")
  sp.selItem, sp.selListing = nil, nil
  try("refresh shopping", ns.UI.Select, "shopping")
  check("the vendor reagent is named under the list", sp.planLine:GetText():find("From a vendor", 1, true) ~= nil
    and sp.planLine:GetText():find("4x", 1, true) ~= nil)
  MidasDB.vendor = nil

  -- Craft tab recalculates by itself when prices change while it's open (no Refresh button)
  try("back to Craft", ns.UI.Select, "craft")
  check("no Refresh button", cp.refreshBtn == nil)
  try("select Flask", cp.list.rows[1]._scripts.OnClick, cp.list.rows[1])
  check("the Buy list prices reagents today and names the usual price when it differs", (function()
    local head, usual = false, false
    for _, r in ipairs(cp.detail.rows) do
      local t = r.l:GetText() or ""
      if t:find("Buy", 1, true) and (r.r:GetText() or ""):find("today", 1, true) and (r.m:GetText() or ""):find("usually", 1, true) then head = true end
      if t:find("x ", 1, true) and (r.m:GetText() or ""):find("%d") then usual = true end   -- a reagent with its usual price
    end
    return head and usual
  end)())
  check("the summary says how fresh the prices are", cp.summary:GetText():find("scanned", 1, true) ~= nil)
  local db = MidasDB.prices["6933|1|Alliance"]
  local savedM, savedH = db[20].m, db[20].h
  db[20].m, db[20].h = 5000, { 5000 }   -- the Flask crashes to 50s
  try("prices changed (a scan or live search finished)", ns.OnPricesChanged)
  local now1
  for _, d in ipairs(cp.data) do if d.name == "Flask" then now1 = d.now end end
  check("the open Craft tab recalculates when prices change", now1 and now1 < 0)
  db[20].m, db[20].h = savedM, savedH
  try("prices changed back", ns.OnPricesChanged)
  for _, d in ipairs(cp.data) do if d.name == "Flask" then now1 = d.now end end
  check("and again when they change back", now1 and now1 > 0)
end

-- Crafting queue: queue from the Craft tab, reagents added up against your bags, count down on a craft, shop
local qw = ns.QueueWindow
if cp and cp.list and qw then
  ns.Queue.Clear()
  local inBags = { [10] = 5 }
  local savedCount = C_Item.GetItemCount
  C_Item.GetItemCount = function(id) return inBags[id] or 0 end
  try("craft tab for the queue", ns.UI.Select, "craft")
  local function clickRecipe(name)
    for _, row in ipairs(cp.list.rows) do
      local d = rawget(row, "data")
      if d and d.name == name then try("select " .. name, row._scripts.OnClick, row); return true end
    end
  end
  clickRecipe("Flask"); cp.detail.crafts:SetText("2")
  try("queue 2 Flasks", cp.detail.queue._scripts.OnClick, cp.detail.queue)
  check("queueing opens the window", qw.frame and qw.frame._shown == true)
  clickRecipe("Snack"); cp.detail.crafts:SetText("3")
  try("queue 3 Snacks", cp.detail.queue._scripts.OnClick, cp.detail.queue)
  check("the Craft tab's Queue button counts crafts", cp.queueBtn:GetText() == "Queue (5)")
  local s = qw.data
  check("both recipes are listed", s and #s.entries == 2 and s.entries[1].e.name == "Flask" and s.entries[2].n == 3)
  local r = {}
  for _, x in ipairs(s.reagents) do r[x.id] = x end
  -- Flask x2: 10 of item 10, 4 of item 11; Snack x3: 3 of item 10
  check("reagents added up across recipes", r[10].need == 13 and r[11].need == 4)
  check("what's in the bags comes off", r[10].have == 5 and r[10].buy == 8)
  check("totals are shown", qw.totalsR:GetText():find("|cff3fb27f+", 1, true) ~= nil)

  -- + and -, then a finished craft counts down
  try("+ on Flask", qw.entries.rows[1].plus._scripts.OnClick, qw.entries.rows[1].plus)
  check("+ adds a craft", ns.Queue.List()[1].n == 3)
  fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", 1)   -- recipe 1 is the Flask
  check("crafting a Flask takes one off", ns.Queue.List()[1].n == 2)

  -- Shop for missing: only what's still needed goes to the Shopping tab
  try("Shop for missing", qw.shop._scripts.OnClick, qw.shop)
  check("Shopping opens with the queue's list", ns.UI.current == "shopping" and sp.plan and sp.plan.title:find("crafting queue", 1, true))
  check("with only the missing amounts", sp.plan.items[10].need == 8 and sp.plan.items[11].need == 4)
  pump(clock + 30)

  -- remove and clear
  try("remove Snack", qw.entries.rows[2].remove._scripts.OnClick, qw.entries.rows[2].remove)
  check("x removes an entry", #ns.Queue.List() == 1)
  try("clear", qw.clear._scripts.OnClick, qw.clear)
  check("Clear empties the queue and says how to fill it", #ns.Queue.List() == 0 and qw.empty._shown == true)
  check("an empty queue can't shop", qw.shop:IsEnabled() == false or qw.data.plan == nil)
  try("/midas queue", _G.SlashCmdList.MIDAS, "queue")
  check("/midas queue toggles the window", qw.frame._shown == false)
  C_Item.GetItemCount = savedCount
end

-- Post tab: posting something you craft shows what it cost to make, the break-even, and profit vs that cost.
-- "Bad Idea" (recorded above) makes item 10 from 1x item 11 (usual 1500): break-even 1500 / 0.95 = 1579 each.
if pp and pp.postBtn then
  try("post tab again", ns.UI.Select, "post")
  local brow
  for _, row in ipairs(pp.blist.rows) do local d = rawget(row, "stack"); if d and d.id == 10 then brow = row end end
  if brow then try("select the crafted item", brow._scripts.OnClick, brow) end
  pump(clock + 30)
  check("Post shows the break-even first, then what it costs to craft",
    pp.craftInfo:GetText():find("^|cffe0b44aBreak%-even") ~= nil and pp.craftInfo:GetText():find("crafted", 1, true) ~= nil)
  pp.qtyBox:SetText("10"); pp.priceBox:SetText("5s")      -- 5s each: under the ~15.8s break-even
  check("a price under the crafting cost gets a warning", pp.warn:GetText():find("Under what it costs you to craft", 1, true) ~= nil)
  check("the cost block adds profit vs craft cost (negative here)", (pp.CalcText()):find("Craft profit", 1, true) ~= nil
    and select(2, pp.CalcText()):find("|cffe66767-", 1, true) ~= nil)
  pp.priceBox:SetText("20s")
  check("over break-even: no craft warning, and a green profit", not pp.warn:GetText():find("Under what it costs", 1, true)
    and select(2, pp.CalcText()):find("|cff3fb27f", 1, true) ~= nil)
  MidasDB.recipes = nil
  try("select it again", brow._scripts.OnClick, brow)
  check("an item you don't craft shows no craft line", pp.craftInfo:GetText() == "" and not (pp.CalcText()):find("Craft profit", 1, true))
end

-- My auctions: repost advice per auction (Post.RepostAdvice), what to do first at the top

do
  local db = MidasDB.prices["6933|1|Alliance"]
  db[10].q, db[11].q = 70, 40
  local savedOwned, savedDeposit = API.GetOwnedAuctions, API.CalculateCommodityDeposit
  API.GetOwnedAuctions = function() return {
    { auctionID = 101, itemKey = { itemID = 10 }, quantity = 5, buyoutAmount = db[10].m },     -- tied for lowest
    { auctionID = 102, itemKey = { itemID = 11 }, quantity = 3, buyoutAmount = 5000 },          -- far above 1500
    { auctionID = 103, itemKey = { itemID = 10 }, quantity = 2, buyoutAmount = 960, status = 1 }, -- sold
    { auctionID = 104, itemKey = { itemID = 11 }, quantity = 1, buyoutAmount = 1550 },          -- 50c over: leave
  } end
  API.CalculateCommodityDeposit = function(id, dur, qty) return 20 * qty end
  local cancelled = {}
  local savedCancel = API.CancelAuction
  API.CancelAuction = function(id) cancelled[#cancelled + 1] = id end
  try("my auctions tab", ns.UI.Select, "auctions")
  local apn = ns.AuctionsPanel
  local data = apn and apn.data or {}
  local verdicts = {}
  for _, d in ipairs(data) do verdicts[d.auctionID] = d.advice.verdict end
  check("far above everyone: repost", verdicts[102] == "repost")
  check("tied for the lowest: lowest", verdicts[101] == "lowest")
  check("50c over on a cheap item: leave it", verdicts[104] == "leave")
  check("sold: sold", verdicts[103] == "sold")
  check("the repost is listed first", data[1] and data[1].auctionID == 102)
  local summaryText = apn and apn.summary:GetText() or ""
  check("the summary counts what to do", summaryText:find("1 to repost", 1, true) and summaryText:find("1 sold", 1, true))
  check("before a check, prices are from the last scan", summaryText:find("from the last scan", 1, true) ~= nil)
  -- Check prices: a live search of the items still up, each once (item 10 has a sold auction too)
  pump(clock + 60)   -- let an earlier live search finish: Check prices waits for none
  local nS = #searches
  try("click Check prices", apn.checkBtn._scripts.OnClick, apn.checkBtn)
  check("checking: the button shows progress", (apn.checkBtn:GetText() or ""):find("Check", 1, true) == 1 and ns.Live.IsActive())
  pump(clock + 60)
  check("Check prices searched the 2 items up, once each", #searches == nS + 2)
  check("after the check the summary says so", apn.summary:GetText():find("prices checked just now", 1, true) ~= nil
    and apn.checkBtn:GetText() == "Check prices")
  local firstRow = apn and apn.list.rows[1]
  check("the first row shows the repost advice", firstRow and firstRow.status:GetText():find("repost", 1, true) ~= nil)
  if firstRow then
    try("hover the repost row", firstRow._scripts.OnEnter, firstRow)
    local R = ns.Reposts
    local savedClicked, cancelFirst = R.Clicked, nil
    R.Clicked = function(...) cancelFirst = cancelled[#cancelled] == 102; return savedClicked(...) end
    try("click its Cancel", firstRow.cancel._scripts.OnClick, firstRow.cancel)
    R.Clicked = savedClicked
    check("Cancel cancels exactly that auction", cancelled[#cancelled] == 102)
    check("the cancel call comes before remembering it for a repost", cancelFirst == true)
    check("nothing is listed to repost before the game confirms the cancel", R.Find(11) == nil)

    -- the game's list no longer has 102: the cancel went through
    local ownedBefore = API.GetOwnedAuctions
    API.GetOwnedAuctions = function()
      local out = {}
      for _, a in ipairs(ownedBefore()) do if a.auctionID ~= 102 then out[#out + 1] = a end end
      return out
    end
    fire("OWNED_AUCTIONS_UPDATED")
    local e = R.Find(11)
    check("a confirmed cancel is listed to repost, with its quantity and the advised price",
      e and e.qty == 3 and e.price and e.price < 5000)
    check("the repost line says it's still in the mailbox", apn.repostText:GetText():find("in the mailbox", 1, true) ~= nil)
    check("Repost next waits until the item is in the bags", not apn.repostBtn:IsEnabled())

    -- the item arrives from the mailbox: 3 Silverleaf in bag 0 slot 3
    local cont = _G.C_Container
    local savedSlots, savedInfo = cont.GetContainerNumSlots, cont.GetContainerItemInfo
    cont.GetContainerNumSlots = function(b) return b == 0 and 3 or 0 end
    cont.GetContainerItemInfo = function(b, s)
      if s == 3 then return { itemID = 11, stackCount = 3 } end
      return savedInfo(b, s)
    end
    fire("BAG_UPDATE_DELAYED")
    check("once in the bags, the line says so and Repost next is enabled",
      apn.repostText:GetText():find("in bags", 1, true) ~= nil and apn.repostBtn:IsEnabled())
    try("click Repost next", apn.repostBtn._scripts.OnClick, apn.repostBtn)
    local pp = ns.PostPanel
    check("Repost next opens the Post tab on that item", ns.UI.current == "post" and pp.sel and pp.sel.id == 11)
    check("the Post tab shows it's waiting to be reposted", pp.repostInfo:GetText():find("To repost: 3", 1, true) ~= nil)
    check("the price box starts at the advised price", e and ns.Post.ParseMoney(pp.priceBox:GetText()) == e.price)
    check("items to repost come first in the bag list", pp.view[1] and pp.view[1].id == 11)
    -- a finished post of those 3 clears the entry
    ns.Post.OnChange({ step = "done", itemID = 11, qty = 3, message = "Posted." })
    check("posting it clears it from the repost list", R.Find(11) == nil)
    cont.GetContainerNumSlots, cont.GetContainerItemInfo = savedSlots, savedInfo
    API.GetOwnedAuctions = ownedBefore
  end
  API.GetOwnedAuctions, API.CalculateCommodityDeposit, API.CancelAuction = savedOwned, savedDeposit, savedCancel
end

-- Bargains (#23): the Scan tab lists the newest scan's bargains; a click searches them on the Shopping tab.
do
  local key = next(MidasDB.prices or {}) or "6933|1|Alliance"
  MidasDB.bargains = { [key] = { t = time(), mode = "quick", pct = 50, list = {
    { id = 10, p = 200, mv = 500, q = 20, off = 0.6 }, { id = 11, p = 700, mv = 1500, q = 40, off = 0.53 } } } }
  try("scan tab open", ns.UI.Select, "scan")
  local scanPanel
  for _, k in ipairs(ns.UI.order) do if k == "scan" then scanPanel = true end end
  check("scan tab exists", scanPanel)
  local before, buysBefore = #searches, #purchases
  local wasOpen = ns.IsAHOpen
  ns.IsAHOpen = function() return false end
  check("Search them all with the AH closed: no error", pcall(ns.ShopForItems, "Bargains", { 10, 11 }))
  check("closed: says to open the AH, searches nothing", #searches == before
    and sp.status:GetText():find("open the auction house", 1, true) ~= nil)
  ns.IsAHOpen = function() return true end
  pump(clock + 600)   -- let an earlier scenario's live search finish
  if ns.Live.IsActive() then
    check("busy: says another search is running", pcall(ns.ShopForItems, "Bargains", { 10, 11 })
      and sp.status:GetText():find("still running", 1, true) ~= nil)
    ns.Live.Cancel()
    pump(clock + 60)
  end
  before = #searches
  local ok = pcall(ns.ShopForItems, "Bargains", { 10, 11 })
  check("Search them all: no error", ok)
  pump(clock + 60)
  ns.IsAHOpen = wasOpen
  check("it opens the Shopping tab", ns.UI.current == "shopping")
  check("on a group of just those items", sp.source and sp.source.name == "Bargains" and #sp.ids == 2)
  check("and searches them live", #searches == before + 2)
  check("nothing was bought or quoted", #purchases == buysBefore)
  sp.source = nil
end

-- the tab split: AH work on the AH's Midas tab, the rest in the /midas window, Craft in both
local function names(t) return table.concat(t, ",") end
check("AH tabs", names(ns.UI.Tabs("ah")) == "scan,shopping,post,auctions,craft")
check("/midas window tabs", names(ns.UI.Tabs("window")) == "prices,groups,craft,settings")
ns.UI.Undock(true)
ns.UI.last.window = "settings"   -- not Craft: showing it again would redraw it for the layout report
ns.UI.Toggle()
check("/midas opens on the last window tab", not ns.UI.docked and ns.UI.current == "settings")
ns.UI.Select("groups")
ns.UI.Select("shopping")
check("an AH tab from the window docks onto the open AH", ns.UI.docked and ns.UI.current == "shopping")
ns.UI.Select("prices")
check("a window tab from the AH undocks", not ns.UI.docked and ns.UI.current == "prices")
ns.UI.Dock(_G.AuctionHouseFrame)
check("the AH's Midas tab reopens the last AH tab", ns.UI.current == "shopping")
check("window tabs are hidden while docked", ns.UI.panels.prices.tab:IsShown() == false and ns.UI.panels.scan.tab:IsShown())
ns.UI.Undock(true)
_G.AuctionHouseFrame:Hide()
local printed
local oldPrint = ns.Print
ns.Print = function(m) printed = m end
ns.UI.Toggle()
ns.UI.Select("post")
check("an AH tab with the AH closed: says so, stays put", not ns.UI.docked and ns.UI.current ~= "post" and printed and printed:find("auction house", 1, true))
ns.Print = oldPrint
_G.AuctionHouseFrame:Show()

-- the tab row must fit the 780 px window (8 tabs at 100 px would not)
local step = ns.UI.TabStep(780, #ns.UI.order)
check("all tabs fit in the window", 12 + step * #ns.UI.order <= 780 and step >= 90)
check("up to 7 tabs keep their full width", ns.UI.TabStep(780, 7) == 100)

-- for tools/layout_report.lua
_G.__smoke = { ns = ns, frames = allFrames, fonts = allFonts }

if #errors == 0 then
  io.write(("smoke test OK: %d files loaded, %d tabs built\n"):format(#order, #ns.UI.order))
else
  for _, e in ipairs(errors) do io.write("ERROR " .. e .. "\n") end
  io.write(#errors .. " problem(s)\n")
  os.exit(1)
end
