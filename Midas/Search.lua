local _, ns = ...

-- Item classification and the search-box query language. Pure logic, no UI.
--
-- Query syntax (space separated, all conditions must hold):
--   word            item name contains "word" (case-insensitive); a bare number also matches the item id
--   mv>5g           market value; also min (lowest price), qty, age, id
--   operators       >  <  >=  <=  =
--   money           5g  50s  12c  1.5g (no suffix = gold)
--   age             2h  30m  3d (no suffix = hours)
--   g:herbs         only items covered by the group named "herbs" (g:flask_stuff for "flask stuff")
--   t:herb          category OR type name contains "herb"  (easiest; use this)
--   c:trade         category (item class) name contains "trade"  (e.g. Trade Goods, Consumable)
--   s:flask         type (item subclass) name contains "flask"   (e.g. Herb, Flask, Cloth)
local Q = {}
ns.Query = Q

local classCache = {}

-- Class/subclass come from static client data (no item loading needed).
function Q.ItemClass(id)
  local c = classCache[id]
  if c then return c end
  c = { c = -1, s = -1, cn = "Unknown", sn = "Unknown" }
  if C_Item and C_Item.GetItemInfoInstant then
    local _, typeName, subName, _, _, classID, subID = C_Item.GetItemInfoInstant(id)
    if classID then
      local cn = (typeName and typeName ~= "") and typeName or ("Class " .. classID)
      local sn = (subName and subName ~= "") and subName or cn
      c = { c = classID, s = subID or 0, cn = cn, sn = sn }
    end
  end
  classCache[id] = c
  return c
end

local function parseMoney(str)
  local num, unit = str:match("^(%d*%.?%d+)([gsc]?)$")
  if not num then return nil end
  local mult = (unit == "s" and 100) or (unit == "c" and 1) or 10000
  return tonumber(num) * mult
end

local function parseAge(str)
  local num, unit = str:match("^(%d*%.?%d+)([mhd]?)$")
  if not num then return nil end
  local mult = (unit == "m" and 60) or (unit == "d" and 86400) or 3600
  return tonumber(num) * mult
end

local function parseNumber(str) return tonumber(str) end

local FIELDS = {
  mv = { get = function(r) return r.mv end, parse = parseMoney },
  min = { get = function(r) return r.m end, parse = parseMoney },
  lowest = { get = function(r) return r.m end, parse = parseMoney },
  qty = { get = function(r) return r.q end, parse = parseNumber },
  age = { get = function(r, now) return now - r.t end, parse = parseAge },
  id = { get = function(r) return r.id end, parse = parseNumber },
}

local OPS = {
  [">"] = function(a, b) return a > b end,
  ["<"] = function(a, b) return a < b end,
  [">="] = function(a, b) return a >= b end,
  ["<="] = function(a, b) return a <= b end,
  ["="] = function(a, b) return a == b end,
  ["=="] = function(a, b) return a == b end,
}

function Q.Parse(text)
  local q = { terms = {}, filters = {} }
  for word in (text or ""):gmatch("%S+") do
    local w = word:lower()
    local handled = false
    local field, op, val = w:match("^(%a+)([<>=]+)(.+)$")
    local f = field and FIELDS[field]
    if f and OPS[op] then
      local v = f.parse(val)
      if v then
        q.filters[#q.filters + 1] = { f = f, op = OPS[op], v = v }
        handled = true
      end
    end
    if not handled then
      local cv = w:match("^c:(.+)$") or w:match("^class:(.+)$")
      local sv = w:match("^s:(.+)$") or w:match("^sub:(.+)$")
      local tv = w:match("^t:(.+)$") or w:match("^type:(.+)$")
      local gv = w:match("^g:(.+)$") or w:match("^group:(.+)$")
      if gv then q.group = gv:gsub("_", " ")
      elseif tv then q.typ = tv:gsub("_", " ")
      elseif cv then q.class = cv:gsub("_", " ")   -- trade_goods matches "Trade Goods"
      elseif sv then q.sub = sv:gsub("_", " ")
      else q.terms[#q.terms + 1] = w end
    end
  end
  return q
end

-- row: { id, name, mv, m, q, t, ci }
function Q.Match(row, q, now)
  for _, flt in ipairs(q.filters) do
    if not flt.op(flt.f.get(row, now), flt.v) then return false end
  end
  if q.groupSet and not q.groupSet[row.id] then return false end   -- set by the caller from q.group
  if q.class and not row.ci.cn:lower():find(q.class, 1, true) then return false end
  if q.sub and not row.ci.sn:lower():find(q.sub, 1, true) then return false end
  if q.typ and not (row.ci.cn:lower():find(q.typ, 1, true) or row.ci.sn:lower():find(q.typ, 1, true)) then return false end
  if #q.terms > 0 then
    local name = row.name and row.name:lower()
    for _, term in ipairs(q.terms) do
      local ok = (name and name:find(term, 1, true)) or (tonumber(term) == row.id)
      if not ok then return false end
    end
  end
  return true
end

-- One row per item for an AH, in the shape Q.Match expects. `nameFn(id)` supplies cached names.
function Q.Rows(ahKey, nameFn)
  local rows = {}
  local db = ahKey and MidasDB.prices and MidasDB.prices[ahKey]
  if not db then return rows end
  for id, rec in pairs(db) do
    rows[#rows + 1] = {
      id = id, name = nameFn and nameFn(id) or nil, ci = Q.ItemClass(id),
      mv = ns.MarketValue(rec.h, rec.ht) or 0, m = rec.m or 0, q = rec.q or 0, t = rec.t or 0,
    }
  end
  return rows
end
