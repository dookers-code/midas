local _, ns = ...

-- Groups: named sets of entries. An entry is either a specific item or a saved search (the same query
-- language as the Prices tab). A group resolves to a list of item ids against an AH's scan data.
--   MidasDB.groups = { { name = "Herbs", created = t, entries = { {type="item", id=2447}, {type="query", text="c:herb"} } }, ... }
local G = {}
ns.Groups = G

local function store()
  MidasDB.groups = MidasDB.groups or {}
  return MidasDB.groups
end

local function trim(s) return (s or ""):match("^%s*(.-)%s*$") end

function G.All() return store() end

function G.Get(name)
  name = trim(name):lower()
  for _, g in ipairs(store()) do
    if g.name:lower() == name then return g end
  end
  return nil
end

function G.Create(name)
  name = trim(name)
  if name == "" then return nil, "Name can't be empty." end
  if G.Get(name) then return nil, "A group with that name already exists." end
  local g = { name = name, created = time(), entries = {} }
  local list = store()
  list[#list + 1] = g
  table.sort(list, function(a, b) return a.name:lower() < b.name:lower() end)
  return g
end

function G.Delete(g)
  local list = store()
  for i, x in ipairs(list) do
    if x == g then table.remove(list, i); return true end
  end
  return false
end

function G.Rename(g, newName)
  newName = trim(newName)
  if newName == "" then return false, "Name can't be empty." end
  local other = G.Get(newName)
  if other and other ~= g then return false, "A group with that name already exists." end
  g.name = newName
  table.sort(store(), function(a, b) return a.name:lower() < b.name:lower() end)
  return true
end

-- Adds item ids (skipping ones already present). Returns how many were new.
function G.AddItems(g, ids)
  local have = {}
  for _, e in ipairs(g.entries) do if e.type == "item" then have[e.id] = true end end
  local added = 0
  for _, id in ipairs(ids) do
    if not have[id] then
      have[id] = true
      g.entries[#g.entries + 1] = { type = "item", id = id }
      added = added + 1
    end
  end
  return added
end

function G.AddQuery(g, text)
  text = trim(text)
  if text == "" then return false end
  for _, e in ipairs(g.entries) do
    if e.type == "query" and e.text == text then return false end
  end
  g.entries[#g.entries + 1] = { type = "query", text = text }
  return true
end

function G.RemoveEntry(g, index)
  if g.entries[index] then table.remove(g.entries, index); return true end
  return false
end

-- Item ids a group covers for the given scan rows (see ns.Query.Rows), unique, in a stable order.
function G.Resolve(g, rows, now)
  now = now or time()
  local out, seen = {}, {}
  local function add(id) if not seen[id] then seen[id] = true; out[#out + 1] = id end end
  for _, e in ipairs(g.entries) do
    if e.type == "item" then
      add(e.id)
    elseif e.type == "query" then
      local q = ns.Query.Parse(e.text)
      for _, r in ipairs(rows) do
        if ns.Query.Match(r, q, now) then add(r.id) end
      end
    end
  end
  return out
end

-- How many scanned items a saved search matches right now.
function G.CountMatches(text, rows, now)
  local q = ns.Query.Parse(text)
  local n = 0
  now = now or time()
  for _, r in ipairs(rows) do if ns.Query.Match(r, q, now) then n = n + 1 end end
  return n
end

-- Pasted text -> item ids. Accepts item ids, item links, "item:123", or exact item names
-- (names resolve through the cache of names the client has loaded). Returns ids, notFound.
local nameIndex, nameIndexSize
local function lookupByName(name)
  local names = MidasDB.names or {}
  local size = 0
  for _ in pairs(names) do size = size + 1 end
  if nameIndexSize ~= size then
    nameIndex = {}
    for id, n in pairs(names) do nameIndex[n:lower()] = id end
    nameIndexSize = size
  end
  return nameIndex[name:lower()]
end

function G.ParseNames(text)
  local ids, notFound, seen = {}, {}, {}
  for piece in (text or ""):gmatch("[^\r\n,;]+") do
    piece = trim(piece)
    if piece ~= "" then
      local id = tonumber(piece:match("item:(%d+)")) or tonumber(piece:match("^(%d+)$"))
      if not id then
        local bracket = piece:match("%[(.-)%]")   -- "[Flask of Titans]" from a chat link
        id = lookupByName(bracket or piece)
      end
      if id then
        if not seen[id] then seen[id] = true; ids[#ids + 1] = id end
      else
        notFound[#notFound + 1] = piece
      end
    end
  end
  return ids, notFound
end

-- Tradable items currently in the player's bags (soulbound items are skipped).
function G.BagItems()
  local ids, seen = {}, {}
  if not (C_Container and C_Container.GetContainerNumSlots) then return ids end
  for bag = 0, 5 do
    local slots = C_Container.GetContainerNumSlots(bag) or 0
    for slot = 1, slots do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID and not info.isBound and not seen[info.itemID] then
        seen[info.itemID] = true
        ids[#ids + 1] = info.itemID
      end
    end
  end
  return ids
end

-- Tradable items in bags as { id, count } stacks totalled per item (soulbound items skipped).
function G.BagStacks()
  local totals, order = {}, {}
  if not (C_Container and C_Container.GetContainerNumSlots) then return order end
  for bag = 0, 5 do
    local slots = C_Container.GetContainerNumSlots(bag) or 0
    for slot = 1, slots do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID and not info.isBound then
        if not totals[info.itemID] then
          -- bag/slot/stack: where the first stack is (posting needs an item location)
          totals[info.itemID] = { id = info.itemID, count = 0, bag = bag, slot = slot, stack = info.stackCount or 1 }
          order[#order + 1] = totals[info.itemID]
        end
        totals[info.itemID].count = totals[info.itemID].count + (info.stackCount or 1)
      end
    end
  end
  return order
end
