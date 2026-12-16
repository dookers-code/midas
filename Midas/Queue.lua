local _, ns = ...

-- Crafting queue: recipes you mean to craft, how many of each, and everything they need added up.
--   MidasDB.queue[playerGUID] = { { id = recipeID, prof = professionName, n = crafts }, ... }
-- The summary prices it with Crafts.R.Evaluate (today's prices, vendor prices), subtracts what's already in
-- your bags, and turns what's missing into a shopping list for the Shopping tab (same shape as
-- Crafts.R.ShoppingPlan). Each successful craft (UNIT_SPELLCAST_SUCCEEDED with the recipe's spell ID, which
-- is the recipe ID on this client) takes one off the queue.
local Q = {}
ns.Queue = Q

local function guid() return UnitGUID and UnitGUID("player") end

function Q.Log(msg)
  MidasDB.queueLog = MidasDB.queueLog or {}
  table.insert(MidasDB.queueLog, date("%m-%d %H:%M:%S ") .. msg)
  while #MidasDB.queueLog > 40 do table.remove(MidasDB.queueLog, 1) end
end

local function changed() if ns.OnQueueChanged then pcall(ns.OnQueueChanged) end end

-- The queue of a character (created on first use).
function Q.List(g)
  g = g or guid()
  if not g then return {} end
  MidasDB.queue = MidasDB.queue or {}
  MidasDB.queue[g] = MidasDB.queue[g] or {}
  return MidasDB.queue[g]
end

-- Add n crafts of a recipe; a recipe already queued just gets more.
function Q.Add(recipeID, prof, n, g)
  n = math.max(1, math.floor(tonumber(n) or 1))
  local list = Q.List(g)
  for _, it in ipairs(list) do
    if it.id == recipeID then it.n = it.n + n; changed(); return it end
  end
  local it = { id = recipeID, prof = prof, n = n }
  list[#list + 1] = it
  changed()
  return it
end

-- Set how many crafts of the i-th entry are queued; 0 or less removes it.
function Q.Set(i, n, g)
  local list = Q.List(g)
  if not list[i] then return end
  n = math.floor(tonumber(n) or 0)
  if n <= 0 then table.remove(list, i) else list[i].n = n end
  changed()
end

function Q.Clear(g)
  local list = Q.List(g)
  for i = #list, 1, -1 do list[i] = nil end
  changed()
end

function Q.Count(g)
  local n = 0
  for _, it in ipairs(Q.List(g)) do n = n + it.n end
  return n
end

-- How many of an item you carry (bags only: the bank can't be crafted from).
function Q.Have(id)
  if C_Item and C_Item.GetItemCount then
    local ok, n = pcall(C_Item.GetItemCount, id)
    if ok and type(n) == "number" then return n end
  end
  return 0
end

-- Everything about the queue, priced. haveFn(id) defaults to Q.Have.
--   entries  = { { it, e (Crafts.R.Evaluate result + name/prof), n } } in queue order
--   reagents = { { id, need, have, buy, today (each), usual (each), vendor, limit } } in first-seen order
--   buyCost  = what the missing reagents cost today (nil if one has no price)
--   allCost  = every reagent for every craft at today's prices (nil if one has no price)
--   sale     = what everything sells for at today's price, after the AH cut (nil if a product has no price)
--   profit   = sale - allCost          plan = a shopping list of what's missing (nil when nothing is)
function Q.Summary(g, db, listings, haveFn, now)
  haveFn = haveFn or Q.Have
  local R = ns.Crafts
  local char = MidasDB.recipes and MidasDB.recipes[g or guid() or ""]
  local out = { entries = {}, reagents = {}, buyCost = 0, allCost = 0, sale = 0 }
  local byId = {}
  for _, it in ipairs(Q.List(g)) do
    local recipe = char and char.profs and char.profs[it.prof] and char.profs[it.prof].list
      and char.profs[it.prof].list[it.id]
    if recipe then
      local e = R.Evaluate(recipe, db, now, listings)
      e.id, e.name, e.prof, e.recipe = it.id, recipe.n or ("recipe " .. it.id), it.prof, recipe
      out.entries[#out.entries + 1] = { it = it, e = e, n = it.n }
      -- the same break-even per reagent the Shopping list uses, for this recipe
      local limits = R.ShoppingPlan(e, 1).items
      for _, p in ipairs(e.parts) do
        local r = byId[p.id]
        if not r then
          r = { id = p.id, need = 0, today = p.today, usual = p.each, vendor = (p.source == "vendor") and p.each or nil }
          byId[p.id] = r
          out.reagents[#out.reagents + 1] = r
        end
        r.need = r.need + p.q * it.n
        -- a reagent shared by two recipes: the lower break-even, so neither craft loses money
        local lim = limits[p.id] and limits[p.id].limit
        if lim and (not r.limit or lim < r.limit) then r.limit = lim end
      end
      if e.budget and out.sale then out.sale = out.sale + e.budget * it.n else out.sale = nil end
    else
      out.entries[#out.entries + 1] = { it = it, n = it.n, missingRecipe = true }
    end
  end
  for _, r in ipairs(out.reagents) do
    r.have = haveFn(r.id) or 0
    r.buy = math.max(0, r.need - r.have)
    if r.today then
      if out.allCost then out.allCost = out.allCost + r.today * r.need end
      if out.buyCost then out.buyCost = out.buyCost + r.today * r.buy end
    else
      out.allCost, out.buyCost = nil, nil
    end
  end
  if #out.entries == 0 then out.sale = nil end
  if out.sale and out.allCost then out.profit = out.sale - out.allCost end

  -- shopping list of what's missing, for ns.ShopForPlan
  local plan = { title = ("crafting queue (%d crafts)"):format(Q.Count(g)), crafts = 1, ids = {}, items = {} }
  for _, r in ipairs(out.reagents) do
    if r.buy > 0 then
      plan.ids[#plan.ids + 1] = r.id
      plan.items[r.id] = { need = r.buy, max = r.usual, limit = r.limit, bought = 0, vendor = r.vendor }
    end
  end
  if #plan.ids > 0 then out.plan = plan end
  return out
end

-- A craft finished: take one off the matching queue entry (and drop it at zero).
function Q.OnCraft(spellID, g)
  if not spellID then return false end
  local list = Q.List(g)
  for i, it in ipairs(list) do
    if it.id == spellID then
      it.n = it.n - 1
      if it.n <= 0 then table.remove(list, i) end
      Q.Log(("crafted %s: %s left"):format(tostring(spellID), it.n > 0 and it.n or "none, removed"))
      changed()
      return true
    end
  end
  return false
end

local f = CreateFrame("Frame")
pcall(f.RegisterEvent, f, "UNIT_SPELLCAST_SUCCEEDED")
f:SetScript("OnEvent", function(_, ev, unit, _, spellID)
  if ev == "UNIT_SPELLCAST_SUCCEEDED" and unit == "player" then pcall(Q.OnCraft, spellID) end
end)
Q.frame = f   -- for the tests
