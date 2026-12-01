-- Run with: lua5.1 tests/ui_smoke.lua   (from the repo root)
-- Loads every addon file in TOC order against a permissive stand-in for the WoW API, then builds every tab
-- and fires the main button handlers. This finds nil calls, bad load order and typos; it cannot judge layout.
local errors = {}
local function note(where, err) errors[#errors + 1] = where .. ": " .. tostring(err) end

local function newFrame()
  local f = { _scripts = {}, _shown = true, _text = "" }
  return setmetatable(f, { __index = function(t, k)
    local fn
    if k == "SetScript" then fn = function(self, name, h) self._scripts[name] = h end
    elseif k == "GetScript" then fn = function(self, name) return self._scripts[name] end
    elseif k == "HookScript" then fn = function(self, name, h) self._scripts[name] = h end
    elseif k == "SetText" then fn = function(self, s) self._text = s end
    elseif k == "GetText" then fn = function(self) return self._text end
    elseif k == "Show" then fn = function(self) self._shown = true end
    elseif k == "Hide" then fn = function(self) self._shown = false end
    elseif k == "SetShown" then fn = function(self, v) self._shown = v and true or false end
    elseif k == "IsShown" then fn = function(self) return self._shown end
    elseif k == "CreateTexture" or k == "CreateFontString" then fn = function() return newFrame() end
    elseif k == "GetParent" then fn = function(self) return self._parent or newFrame() end
    elseif k == "SetParent" then fn = function(self, p) self._parent = p end
    elseif k == "GetNumPoints" then fn = function() return 0 end
    elseif k == "GetChecked" or k == "IsEnabled" then fn = function() return false end
    elseif k == "GetFrameStrata" then fn = function() return "MEDIUM" end
    elseif k == "GetFrameLevel" then fn = function() return 1 end
    elseif k:sub(1, 3) == "Get" then fn = function() return 100 end
    else fn = function() end end
    rawset(t, k, fn)
    return fn
  end })
end

local allFrames = {}
_G.CreateFrame = function() local f = newFrame(); allFrames[#allFrames + 1] = f; return f end
_G.UIParent = newFrame()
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
}
_G.C_Container = { GetContainerNumSlots = function(b) return b == 0 and 2 or 0 end,
  GetContainerItemInfo = function(b, s) return ({ { itemID = 10, stackCount = 5 }, { itemID = 20, stackCount = 1 } })[s] end }
_G.C_AuctionHouse = setmetatable({
  IsThrottledMessageSystemReady = function() return true end,
  GetOwnedAuctions = function() return { { auctionID = 1, itemKey = { itemID = 10 }, quantity = 5, buyoutAmount = 500, itemLink = "[Peacebloom]" } } end,
  HasFullBrowseResults = function() return true end,
  GetBrowseResults = function() return {} end,
  MakeItemKey = function(id) return { itemID = id } end,
}, { __index = function() return function() end end })
_G.MidasDB = {}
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
for _, c in ipairs({ "", "help", "ah", "price 10", "price item:11", "debug", "debug" }) do try("/midas " .. c, cmd, c) end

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
local browseResults = {}
local API = _G.C_AuctionHouse
local byName = { Peacebloom = { 10, 480, 300 }, Silverleaf = { 11, 1500, 40 } }
API.SendBrowseQuery = function(q)
  C_Timer.After(0.2, function()
    browseResults = {}
    local r = byName[q.searchString]
    if r then browseResults = { { itemKey = { itemID = r[1] }, minPrice = r[2], totalQuantity = r[3] } } end
    fire("AUCTION_HOUSE_BROWSE_RESULTS_UPDATED")
  end)
end
API.GetBrowseResults = function() return browseResults end
API.SendSearchQuery = function(key)
  C_Timer.After(0.3, function() fire("COMMODITY_SEARCH_RESULTS_UPDATED", key.itemID) end)
end
API.GetNumCommoditySearchResults = function() return 2 end
API.GetCommoditySearchResultInfo = function(id, i) return ({ { unitPrice = 480, quantity = 20, ownerName = "Alice" }, { unitPrice = 500, quantity = 50, ownerName = "Bob" } })[i] end
API.GetCommoditySearchResultsQuantity = function() return 320 end
local purchases = {}
API.StartCommoditiesPurchase = function(id, qty)
  purchases[#purchases + 1] = "start:" .. id .. ":" .. qty
  C_Timer.After(0.2, function() fire("COMMODITY_PRICE_UPDATED", 480, 480 * qty) end)
end
API.ConfirmCommoditiesPurchase = function(id, qty)
  purchases[#purchases + 1] = "confirm:" .. id .. ":" .. qty
  C_Timer.After(0.2, function() fire("COMMODITY_PURCHASE_SUCCEEDED") end)
end

local sp = ns.ShoppingPanel
try("shopping tab open", ns.UI.Select, "shopping")
check("shopping panel exposed and built", sp and sp.searchBtn and sp.rlist and sp.llist)
if sp and sp.searchBtn then
  sp.source = ns.Groups.Get("Herbs")
  sp.filterBox:SetText("")
  try("click Search", sp.searchBtn._scripts.OnClick, sp.searchBtn)
  pump(clock + 30)
  check("search covered the 3 resolved items", #sp.ids == 3)
  check("results built from fresh data", #sp.data == 3)
  local first = sp.data[1]
  check("best deal / available items sort before sold out", first and not first.soldOut)
  local peace
  for _, d in ipairs(sp.data) do if d.id == 10 then peace = d end end
  check("Peacebloom updated from the browse query", peace and peace.m == 480 and peace.q == 300)

  -- select Peacebloom: listings load in full mode
  for i, row in ipairs(sp.rlist.rows) do
    if row._shown ~= false and row.itemID == 10 then try("select item row", row._scripts.OnClick, row) end
  end
  pump(clock + 30)
  local ls = MidasDB.listings["6933|1|Alliance"] and MidasDB.listings["6933|1|Alliance"][10]
  check("listings loaded with commodity kind", ls and ls.k == "commodity" and #ls.l == 2 and ls.l[1].o == "Alice")
  check("listing list shows 2 rows", #sp.llist.data == 2)

  -- buy 5: Buy -> quote -> Confirm -> success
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
  pump(clock + 5)   -- listings reload after a purchase
end

if #errors == 0 then
  io.write(("smoke test OK: %d files loaded, %d tabs built\n"):format(#order, #ns.UI.order))
else
  for _, e in ipairs(errors) do io.write("ERROR " .. e .. "\n") end
  io.write(#errors .. " problem(s)\n")
  os.exit(1)
end
