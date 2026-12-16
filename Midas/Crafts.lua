local _, ns = ...

-- Recipe recorder (crafting profit, step 1). The game only tells an addon about a profession's recipes while
-- that profession's window is open, so every time you open one, Midas saves what each recipe makes and what it
-- needs. The profit view (step 3) and the desktop app (step 4) price those recipes from the price database.
--
--   MidasDB.recipes[playerGUID] = { name = "Char", profs = { [professionName] = {
--     t = recorded at, id = professionID, skill = 225, max = 300, n = number of recipes,
--     list = { [recipeID] = { n = name, out = itemID or nil, qmin = 1, qmax = 1, learned = true or nil,
--                             r = { { id = reagent itemID, q = quantity }, ... }, skipped = optional slots } } } } }
--
-- MidasDB.probe.craft[professionName] keeps the raw answers for a few recipes, so the field names this client
-- really uses can be checked (the rule in CLAUDE.md: build from probes of this client).
-- Nothing here is a protected call: these are read-only questions about the open profession window.
local R = {}
ns.Crafts = R

R.SAMPLES = 3       -- recipes whose raw answers are kept in the probe
R.DELAY = 1         -- seconds to wait after the last window event before reading (they come in bursts)

function R.Log(msg)
  MidasDB.craftLog = MidasDB.craftLog or {}
  table.insert(MidasDB.craftLog, date("%m-%d %H:%M:%S ") .. msg)
  while #MidasDB.craftLog > 40 do table.remove(MidasDB.craftLog, 1) end
end

-- A plain copy of a table the game returned, safe to keep in SavedVariables: functions and userdata become
-- their type name, and nesting stops at `depth` (6 reaches a schematic's reagent item IDs).
function R.Raw(v, depth)
  depth = depth or 6
  local t = type(v)
  if t == "table" then
    if depth <= 0 then return "table" end
    local out = {}
    for k, x in pairs(v) do
      if type(k) == "string" or type(k) == "number" then out[k] = R.Raw(x, depth - 1) end
    end
    return out
  elseif t == "string" or t == "number" or t == "boolean" or t == "nil" then
    return v
  end
  return t
end

local function call(fn, ...)
  if not fn then return nil end
  local ok, a = pcall(fn, ...)
  if ok then return a end
  return nil
end

-- Is this slot one every craft needs (basic), or an optional/finishing reagent? Newer schematics say so with
-- reagentType (Enum.CraftingReagentType.Basic); older ones may only have `required`.
local function isBasic(slot)
  local types = Enum and Enum.CraftingReagentType
  if slot.reagentType ~= nil and types and types.Basic ~= nil then return slot.reagentType == types.Basic end
  return slot.required ~= false
end

local function rememberName(id)
  if not id or (MidasDB.names and MidasDB.names[id]) then return end
  local name = C_Item and call(C_Item.GetItemNameByID, id)
  if name and name ~= "" then MidasDB.names = MidasDB.names or {}; MidasDB.names[id] = name end
end

-- One recipe as Midas keeps it, from GetRecipeInfo + GetRecipeSchematic. nil without a schematic.
function R.ReadRecipe(id, info, schematic)
  if type(schematic) ~= "table" then return nil end
  local rec = {
    n = (info and info.name) or schematic.name,
    out = schematic.outputItemID,
    qmin = schematic.quantityMin, qmax = schematic.quantityMax,
    learned = (info and info.learned) and true or nil,
    r = {},
  }
  local skipped = 0
  for _, slot in ipairs(schematic.reagentSlotSchematics or {}) do
    local first = slot.reagents and slot.reagents[1]
    if isBasic(slot) and first and first.itemID then
      rec.r[#rec.r + 1] = { id = first.itemID, q = slot.quantityRequired or 1 }
      rememberName(first.itemID)
    else
      skipped = skipped + 1
    end
  end
  if skipped > 0 then rec.skipped = skipped end
  rememberName(rec.out)
  return rec
end

-- Read the open profession window. Returns the profession record and its name, or nil and why not.
function R.ReadOpen(now)
  local ui = C_TradeSkillUI
  if not (ui and ui.GetAllRecipeIDs and ui.GetRecipeSchematic) then return nil, "no C_TradeSkillUI" end
  -- someone else's profession (a link or a guild list) is not yours to craft from
  if call(ui.IsTradeSkillLinked) or call(ui.IsTradeSkillGuild) or call(ui.IsNPCCrafting) then return nil, "not your own profession" end
  local base = call(ui.GetBaseProfessionInfo)
  local name = type(base) == "table" and base.professionName
  if not name or name == "" then return nil, "no profession name" end
  local ids = call(ui.GetAllRecipeIDs)
  if type(ids) ~= "table" or #ids == 0 then return nil, "no recipes yet" end

  local prof = { t = now, id = base.professionID, skill = base.skillLevel, max = base.maxSkillLevel, list = {}, n = 0 }
  local probe = { t = now, base = R.Raw(base), recipes = #ids, samples = {} }
  for _, id in ipairs(ids) do
    local info = call(ui.GetRecipeInfo, id)
    local schematic = call(ui.GetRecipeSchematic, id, false)
    local rec = R.ReadRecipe(id, info, schematic)
    if rec then
      prof.list[id] = rec
      prof.n = prof.n + 1
      if #probe.samples < R.SAMPLES and #rec.r > 0 then
        probe.samples[#probe.samples + 1] = { id = id, info = R.Raw(info), schematic = R.Raw(schematic) }
      end
    end
  end
  return prof, name, probe
end

-- Read and save the open profession for the logged-in character.
function R.Record(now)
  now = now or time()
  local prof, name, probe = R.ReadOpen(now)
  if not prof then R.Log("not recorded: " .. tostring(name)); return nil end
  local guid = UnitGUID and UnitGUID("player")
  if not guid then return nil end
  MidasDB.recipes = MidasDB.recipes or {}
  local char = MidasDB.recipes[guid] or { profs = {} }
  MidasDB.recipes[guid] = char
  char.name = UnitName and UnitName("player") or char.name
  char.profs[name] = prof
  MidasDB.probe = MidasDB.probe or {}
  MidasDB.probe.craft = MidasDB.probe.craft or {}
  MidasDB.probe.craft[name] = probe
  local learned = 0
  for _, rec in pairs(prof.list) do if rec.learned then learned = learned + 1 end end
  R.Log(("%s: %d recipes (%d known), skill %s/%s"):format(name, prof.n, learned, tostring(prof.skill), tostring(prof.max)))
  if ns.OnCraftsChanged then pcall(ns.OnCraftsChanged) end   -- the Craft tab refreshes if it's open
  return prof, name
end

-- Events. The window sends several in a row while it loads, so reading waits until they stop.
local pending = false
local function later()
  if pending then return end
  pending = true
  local function run() pending = false; local ok, err = pcall(R.Record); if not ok then R.Log("failed: " .. tostring(err)) end end
  if C_Timer and C_Timer.After then C_Timer.After(R.DELAY, run) else run() end
end

local handlers = {
  TRADE_SKILL_SHOW = later,
  TRADE_SKILL_LIST_UPDATE = later,
  TRADE_SKILL_DATA_SOURCE_CHANGED = later,
}
R.handlers = handlers   -- for the tests

local f = CreateFrame("Frame")
for ev in pairs(handlers) do pcall(f.RegisterEvent, f, ev) end   -- an event unknown to this client must not break loading
f:SetScript("OnEvent", function(_, ev, ...)
  local h = handlers[ev]
  if h then h(...) end
end)

-- Profit (crafting step 3) ---------------------------------------------------------------------------------
R.AH_CUT = 0.05     -- the auction house keeps 5% of the sale price

-- The price database to use: the open AH's, otherwise the one used last. Returns key, db.
function R.PriceDB()
  local key = (ns.IsAHOpen and ns.IsAHOpen() and ns.CurrentAHKey and ns.CurrentAHKey()) or MidasDB.activeAH
  return key, key and MidasDB.prices and MidasDB.prices[key]
end

-- What one item is worth: its market value, or its lowest price when there's no history yet. nil if unknown.
function R.ItemValue(db, id)
  local rec = db and id and db[id]
  if not rec then return nil end
  local v = ns.MarketValue(rec.h, rec.ht)
  if not v or v <= 0 then v = rec.m end
  if not v or v <= 0 then return nil end
  return v, rec
end

-- Cost, sale value and profit of crafting one recipe once.
--   cost    = every reagent at its usual value x the amount needed (costToday: at today's prices, see todayEach)
--   sale    = the product's value x how many one craft makes (average of min and max), minus the AH cut
--   profit  = sale - cost (at market value), margin = profit / cost; both nil when a price is missing
--   parts   = { { id, q, each, low, today, todayFrom, tag, vendor, source } }: each = market value (usual),
--             low = lowest listing now, today = what one costs today (ladder / lowest / usual / vendor),
--             tag = "pricey" (now well above market) or "cheap" (now well below), for the buy list;
--             vendor = a merchant's price (Vendor.lua), and when that's cheaper: each = vendor, source = "vendor"
--   missing = reagent ids without a price
-- Buying and selling guidance, so you don't overpay or sell into a crashed market:
--   value / low = the product's market value / lowest listing now (one item)
--   sellAt  = what to list one at: the lowest listing now, but never above market value
--   floor   = the lowest price one can sell at without losing money, buying the reagents today (after the AH cut)
--   now     = profit today: reagents at today's prices, sold at sellAt; profit stays the at-market one
--   budget  = the most all reagents together may cost for one craft to break even at sellAt
--   warn    = { { level = "bad" | "warn" | "good", text = "..." } }, worst first; flag = worst level
R.DUMPED = 0.6     -- product's lowest under 60% of market: someone is dumping, or it's a mistake
R.PRICEY = 1.2     -- reagent's lowest over 120% of market: expensive right now
R.CHEAP = 0.8      -- reagent's lowest under 80% of market: a good time to buy
R.MIN_GAP = 100    -- ...and only when the difference is worth at least 1 silver per craft (copper-level swings are noise)

local LEVEL = { bad = 3, warn = 2, good = 1 }

local function lowest(db, id)
  local rec = db and id and db[id]
  local m = rec and rec.m
  if m and m > 0 then return m end
  return nil
end

R.LADDER_AGE = 3600   -- saved listings younger than this (an hour) price "today" by walking up the ladder

-- What `q` of an item cost right now, per item: the saved listing ladder when it's fresh (Shopping's live search
-- fills it: 20 Icecap may need several listings), otherwise the lowest listing from the last scan, otherwise
-- the usual price. Returns each, and "ladder" / "lowest" / "usual" for where it came from.
local function todayEach(listings, db, id, q, now, usual)
  local ls = listings and listings[id]
  if ls and ls.l and ls.t and now - ls.t < R.LADDER_AGE and ns.Shop and ns.Shop.LadderCost then
    local cost = ns.Shop.LadderCost(ls.l, q)
    if cost and q > 0 then return cost / q, "ladder" end
  end
  local low = lowest(db, id)
  if low then return low, "lowest" end
  return usual, "usual"
end

-- listings (optional): MidasDB.listings[ahKey], for today's prices from the listing ladder.
function R.Evaluate(recipe, db, now, listings)
  now = now or time()
  local e = { cost = 0, costToday = 0, parts = {}, missing = {}, warn = {} }
  local function warn(level, text, kind) e.warn[#e.warn + 1] = { level = level, text = text, kind = kind } end
  local function name(id) return (MidasDB.names and MidasDB.names[id]) or ("item " .. tostring(id)) end

  for _, r in ipairs(recipe.r or {}) do
    local each = R.ItemValue(db, r.id)
    local low = lowest(db, r.id)
    local part = { id = r.id, q = r.q, each = each, low = low }
    -- a merchant sells it for less than the auction house (Vendor.lua): buy it there
    local v = MidasDB.vendor and MidasDB.vendor[r.id]
    if v and v.p and v.p > 0 then
      part.vendor = v.p
      if not each or v.p <= each then
        each, low = v.p, nil
        part.each, part.low, part.source = v.p, nil, "vendor"
      end
    end
    if each and low then
      if low > each * R.PRICEY and (low - each) * r.q >= R.MIN_GAP then
        part.tag = "pricey"
        warn("warn", ("%s costs more than usual right now (%s, market %s): buy only what you need."):format(
          name(r.id), ns.Money(low), ns.Money(each)))
      elseif low < each * R.CHEAP and (each - low) * r.q >= R.MIN_GAP then
        part.tag = "cheap"
        warn("good", ("%s is cheap right now (%s, market %s): a good time to stock up."):format(
          name(r.id), ns.Money(low), ns.Money(each)))
      end
    end
    e.parts[#e.parts + 1] = part
    -- today's price: the vendor's when that's where it's bought, else what the AH asks right now
    if part.source == "vendor" then part.today, part.todayFrom = part.each, "vendor"
    elseif each then part.today, part.todayFrom = todayEach(listings, db, r.id, r.q, now, each) end
    if each then
      e.cost = e.cost + each * r.q
      e.costToday = e.costToday + part.today * r.q
    else
      e.missing[#e.missing + 1] = r.id
      warn("bad", ("No price for %s yet: scan it before trusting this recipe."):format(name(r.id)))
    end
  end

  local value, rec = R.ItemValue(db, recipe.out)
  e.amount = ((recipe.qmin or 1) + (recipe.qmax or recipe.qmin or 1)) / 2
  local keep = 1 - R.AH_CUT
  if value then
    e.value, e.low = value, lowest(db, recipe.out)
    e.sale = value * e.amount * keep
    e.listed, e.seen = rec.q, rec.t
    e.sellAt = math.min(value, e.low or value)
    e.budget = e.sellAt * e.amount * keep
  else
    warn("bad", ("No price for %s yet: scan it to see what it sells for."):format(name(recipe.out)))
  end
  if #e.missing > 0 then e.costToday = nil end
  -- the lowest one can sell at without losing money, buying the reagents today
  if e.costToday and e.amount > 0 then e.floor = e.costToday / (e.amount * keep) end
  if e.sale and #e.missing == 0 then
    e.profit = e.sale - e.cost              -- at market: usual reagent prices, usual sale price
    e.now = e.budget - e.costToday          -- today: reagents at today's prices, sold at today's lowest
    if e.cost > 0 then e.margin = e.profit / e.cost end
  end

  if e.low and e.value and e.low < e.value * R.DUMPED and (e.value - e.low) * e.amount >= R.MIN_GAP then
    warn("warn", ("The lowest listing is far under market (%s, market %s): someone may be dumping, or it's a "
      .. "mistake. Check the auction house before crafting."):format(ns.Money(e.low), ns.Money(e.value)))
  end
  if e.low and e.floor and e.low < e.floor then
    warn("bad", ("Selling now loses money: the lowest listing is %s, and you need at least %s per item. "
      .. "Wait, or craft something else."):format(ns.Money(e.low), ns.Money(e.floor)), "loses")
  end
  local staleH = (ns.S and ns.S("staleHours")) or 24
  if e.seen and now - e.seen > staleH * 3600 then
    warn("warn", ("Prices are from %s: scan again before buying."):format(ns.Ago(e.seen)))
  end

  table.sort(e.warn, function(a, b) return LEVEL[a.level] > LEVEL[b.level] end)
  -- The list's warning mark. "Loses money today" is left out: most recipes don't pay, and the list's red
  -- "Today" number already says so; the mark is for things that are easy to miss.
  for _, w in ipairs(e.warn) do
    if w.kind ~= "loses" then e.flag = w.level; break end
  end
  return e
end

-- One row per recipe of a character, priced. opts: knownOnly (default true), prof (a profession name, or nil
-- for all). Recipes that make no item (enchants and the like) are left out: there's nothing to sell.
function R.Rows(guid, db, opts)
  opts = opts or {}
  local char = MidasDB.recipes and MidasDB.recipes[guid]
  local out = {}
  if not char then return out end
  for profName, prof in pairs(char.profs or {}) do
    if not opts.prof or opts.prof == profName then
      for id, recipe in pairs(prof.list or {}) do
        if recipe.out and (opts.knownOnly == false or recipe.learned) then
          local e = R.Evaluate(recipe, db, opts.now, opts.listings)
          e.id, e.name, e.prof, e.recipe = id, recipe.n or ("recipe " .. id), profName, recipe
          out[#out + 1] = e
        end
      end
    end
  end
  return out
end

-- Sort rows by "now", "profit", "margin", "cost", "sale" or "name". Rows without that number always go last.
function R.Sort(rows, by, desc)
  table.sort(rows, function(a, b)
    if by == "name" then
      if a.name ~= b.name then if desc then return a.name > b.name end return a.name < b.name end
      return a.id < b.id
    end
    local x, y = a[by], b[by]
    if x == nil and y == nil then return a.name < b.name end
    if x == nil then return false end
    if y == nil then return true end
    if x ~= y then if desc then return x > y end return x < y end
    return a.name < b.name
  end)
  return rows
end

-- The recipe this character uses to make `itemID`, evaluated, for the Post tab: nil if they don't craft it.
-- A known recipe wins over an unknown one; between two, the one that's cheapest per item today.
-- Adds eachToday / eachUsual = what one item costs to make (reagent cost / amount made).
function R.ForProduct(guid, itemID, db, listings, now)
  local char = MidasDB.recipes and guid and MidasDB.recipes[guid]
  if not char or not itemID then return nil end
  local best
  for profName, prof in pairs(char.profs or {}) do
    for id, recipe in pairs(prof.list or {}) do
      if recipe.out == itemID then
        local e = R.Evaluate(recipe, db, now, listings)
        e.id, e.name, e.prof, e.recipe = id, recipe.n or ("recipe " .. id), profName, recipe
        if e.costToday and e.amount and e.amount > 0 then e.eachToday = e.costToday / e.amount end
        if #e.missing == 0 and e.amount and e.amount > 0 then e.eachUsual = e.cost / e.amount end
        local better = not best
          or (recipe.learned and not best.recipe.learned)
          or ((recipe.learned and true) == (best.recipe.learned and true)
              and (e.eachToday or math.huge) < (best.eachToday or math.huge))
        if better then best = e end
      end
    end
  end
  return best
end

-- A shopping list for `crafts` crafts of one evaluated recipe, for the Shopping tab:
--   { title = "3x Flask", crafts = 3, ids = { reagent ids in recipe order },
--     items = { [id] = { need, max, limit, bought = 0 } } }
--   need  = how many in total
--   max   = the usual price (market value): at or under it is a good buy
--   limit = break-even: the most one can cost, with the other reagents at their usual price, before the craft
--           stops making money at today's sale price. Over max but under limit = pricier than usual, still worth it.
-- A reagent used in two slots is merged into one line. max/limit are nil when a price is missing.
function R.ShoppingPlan(e, crafts)
  crafts = math.max(1, math.floor(tonumber(crafts) or 1))
  local plan = { title = ("%dx %s"):format(crafts, e.name or "recipe"), crafts = crafts, recipe = e.id, ids = {}, items = {} }
  local perCraft = {}
  for _, p in ipairs(e.parts or {}) do
    local it = plan.items[p.id]
    if not it then
      -- vendor = the merchant's price when that's where it's cheapest: no auction house search needed
      it = { need = 0, max = p.each, bought = 0, vendor = (p.source == "vendor") and p.each or nil }
      plan.items[p.id] = it
      plan.ids[#plan.ids + 1] = p.id
    end
    it.need = it.need + p.q * crafts
    perCraft[p.id] = (perCraft[p.id] or 0) + p.q
  end
  if e.budget and e.cost and #(e.missing or {}) == 0 then
    for id, it in pairs(plan.items) do
      local q = perCraft[id]
      if it.max and q > 0 then
        it.limit = math.max(0, (e.budget - (e.cost - it.max * q)) / q)
      end
    end
  end
  return plan
end

-- `/midas craft`: what has been recorded, per character and profession.
function R.Lines()
  local out = {}
  for _, char in pairs(MidasDB.recipes or {}) do
    for name, prof in pairs(char.profs or {}) do
      local learned = 0
      for _, rec in pairs(prof.list or {}) do if rec.learned then learned = learned + 1 end end
      out[#out + 1] = ("%s, %s (%s/%s): %d recipes, %d known, recorded %s"):format(char.name or "?", name,
        tostring(prof.skill or "?"), tostring(prof.max or "?"), prof.n or 0, learned, prof.t and ns.Ago(prof.t) or "never")
    end
  end
  table.sort(out)
  if #out == 0 then out[1] = "no recipes recorded yet: open a profession window" end
  return out
end
