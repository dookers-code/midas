local _, ns = ...

-- Persistent in-game price DB, one table per auction house (AH key = server|mode|Neutral/faction).
-- MidasDB.prices[ahKey][itemID] = { m = latest min, q = latest quantity, t = last seen,
--                                   h = { recent samples of min price, oldest first },
--                                   ht = { the time each sample was taken, same indexes as h } }
-- Samples are at most one per SAMPLE_GAP so MAX_SAMPLES covers roughly two weeks of history.
-- Records saved before timestamps existed only know the time of their newest sample (rec.st); the older
-- entries of ht stay empty and simply don't count towards a trend.
local MAX_SAMPLES = 14
local SAMPLE_GAP = 6 * 3600
local EXPIRE = 30 * 86400

local function median(t)
  local c = {}
  for i, v in ipairs(t) do c[i] = v end
  table.sort(c)
  local n = #c
  if n == 0 then return nil end
  if n % 2 == 1 then return c[math.floor((n + 1) / 2)] end
  local h = math.floor(n / 2)
  return (c[h] + c[h + 1]) / 2
end

-- Robust market value: ignore samples far from the median (one-off crashes or spikes), average the rest.
function ns.MarketValue(h)
  if not h or #h == 0 then return nil end
  if #h < 3 then local s = 0 for _, v in ipairs(h) do s = s + v end return s / #h end
  local med = median(h)
  local sum, n = 0, 0
  for _, v in ipairs(h) do
    if v <= med * 2 and v >= med / 2 then sum = sum + v; n = n + 1 end
  end
  return n > 0 and sum / n or med
end

local function shiftDown(t, n)   -- drop the first of n entries, keeping holes aligned
  for i = 1, n - 1 do t[i] = t[i + 1] end
  t[n] = nil
end

function ns.UpdatePrices(ahKey, items, now)
  MidasDB.prices = MidasDB.prices or {}
  local db = MidasDB.prices[ahKey]
  if not db then db = {}; MidasDB.prices[ahKey] = db end
  for id, v in pairs(items) do
    local rec = db[id]
    if not rec then rec = { h = {} }; db[id] = rec end
    local min = v[1]
    local h = rec.h
    local ht = rec.ht
    if not ht then
      ht = {}
      rec.ht = ht
      if #h > 0 and rec.st then ht[#h] = rec.st end   -- legacy record: only the newest sample's time is known
    end
    -- new sample if enough time passed since the previous one, otherwise refresh the latest
    if #h == 0 or now - (rec.st or 0) >= SAMPLE_GAP then
      h[#h + 1] = min
      ht[#h] = now
      rec.st = now
      if #h > MAX_SAMPLES then
        local n = #h
        shiftDown(h, n)
        shiftDown(ht, n)
      end
    else
      h[#h] = min
    end
    rec.m, rec.q, rec.t = min, v[2], now
  end
  for id, rec in pairs(db) do
    if now - (rec.t or 0) > EXPIRE then db[id] = nil end
  end
  MidasDB.activeAH = ahKey
end

-- Price change over the last `days` (default 7): the latest price against the oldest timestamped sample inside
-- that window. Returns percent change, the earlier price, the latest price and the span in days; nil when there
-- is not enough history yet (needs two timestamped samples at least 6 hours apart).
function ns.Trend(rec, days)
  days = days or 7
  local h, ht = rec and rec.h, rec and rec.ht
  if not h or not ht or #h < 2 then return nil end
  local now = time()
  local last = #h
  local first
  for i = 1, last - 1 do
    local t = ht[i]
    if t and now - t <= days * 86400 then first = i; break end
  end
  if not first then return nil end
  local lastTime = ht[last] or rec.st or now
  local span = lastTime - ht[first]
  if span < 6 * 3600 then return nil end
  local past, cur = h[first], rec.m or h[last]
  if not past or past <= 0 then return nil end
  return (cur / past - 1) * 100, past, cur, span / 86400
end

-- 5416 -> "5,416"
function ns.FmtNum(n)
  local s = tostring(math.floor((n or 0) + 0.5))
  local out = s:reverse():gsub("(%d%d%d)", "%1,")
  out = out:reverse()
  return (out:gsub("^,", ""))
end

-- Live per-listing snapshot for an item (top listings only): MidasDB.listings[ahKey][itemID] = { t, k, l = { {p, q, o, a}, ... } }
function ns.SetListings(ahKey, id, list, now, kind)
  MidasDB.listings = MidasDB.listings or {}
  MidasDB.listings[ahKey] = MidasDB.listings[ahKey] or {}
  -- kind: "commodity" (buy by quantity) or "item" (buy a specific auction)
  MidasDB.listings[ahKey][id] = { t = now, l = list, k = kind }
end

-- The item had no listings when searched live: keep its history but show zero quantity.
function ns.MarkNoListings(ahKey, id, now)
  local rec = MidasDB.prices and MidasDB.prices[ahKey] and MidasDB.prices[ahKey][id]
  if rec then rec.q = 0; rec.t = now end
  if MidasDB.listings and MidasDB.listings[ahKey] then MidasDB.listings[ahKey][id] = nil end
end

function ns.PruneListings(maxAgeSeconds)
  local now = time()
  for _, byItem in pairs(MidasDB.listings or {}) do
    for id, v in pairs(byItem) do
      if now - (v.t or 0) > maxAgeSeconds then byItem[id] = nil end
    end
  end
end

function ns.AHLabel(ahKey) return ahKey:match("([^|]+)$") or ahKey end

-- Bargains (#23): after a scan, the items whose lowest listing is far below their market value. Compared with
-- the market value from *before* this scan, so a cheap listing can't drag its own yardstick down.
ns.BARGAIN_MIN_MV = 100      -- items worth under 1s aren't worth the trip
ns.BARGAIN_MIN_SAMPLES = 3   -- with fewer samples the market value is a plain average: too easily wrong
ns.BARGAIN_MAX = 50          -- the list keeps the deepest discounts only

-- items: { [itemID] = { lowest, quantity, auctions } } from a scan; db: MidasDB.prices[ahKey] before the scan
-- updates it; pct: how far under market value (50 = half price or less). Returns { { id, p, mv, q, off } },
-- deepest discount first; `off` is the share under market (0.6 = 60% under).
function ns.FindBargains(items, db, pct)
  local out = {}
  if not (db and pct and pct > 0) then return out end
  local limit = 1 - pct / 100
  for id, row in pairs(items) do
    local rec = db[id]
    local h = rec and rec.h
    local mv = h and #h >= ns.BARGAIN_MIN_SAMPLES and ns.MarketValue(h)
    local p = row[1]
    if mv and mv >= ns.BARGAIN_MIN_MV and p and p > 0 and p <= mv * limit then
      out[#out + 1] = { id = id, p = p, mv = mv, q = row[2] or 0, off = 1 - p / mv }
    end
  end
  table.sort(out, function(a, b)
    if a.off ~= b.off then return a.off > b.off end
    return a.id < b.id
  end)
  for i = #out, ns.BARGAIN_MAX + 1, -1 do out[i] = nil end
  return out
end

local COIN = {
  g = "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t",
  s = "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t",
  c = "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t",
}

-- 123456 -> "12<gold icon> 34<silver icon> 56<copper icon>", or "12g 34s 56c" in colour when the
-- "moneyIcons" setting is off. (Edit boxes use ns.Post.FormatPlain instead: icons can't be typed.)
function ns.Money(c)
  if not c then return "?" end
  c = math.floor(c + 0.5)
  local g, s, cp = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
  local icons = ns.S and ns.S("moneyIcons")
  local out = {}
  if icons then
    if g > 0 then out[#out + 1] = g .. COIN.g end
    if g > 0 or s > 0 then out[#out + 1] = s .. COIN.s end
    out[#out + 1] = cp .. COIN.c
  else
    if g > 0 then out[#out + 1] = g .. "|cffffd100g|r" end
    if g > 0 or s > 0 then out[#out + 1] = s .. "|cffc0c0c0s|r" end
    out[#out + 1] = cp .. "|cffeda55fc|r"
  end
  return table.concat(out, " ")
end

function ns.Ago(t)
  local d = time() - t
  if d < 90 then return "just now" end
  if d < 5400 then return math.floor(d / 60 + 0.5) .. "m ago" end
  if d < 172800 then return math.floor(d / 3600 + 0.5) .. "h ago" end
  return math.floor(d / 86400 + 0.5) .. "d ago"
end

-- Returns a list of { label, rec, mv } for every AH that has this item, most recently scanned first.
function ns.LookupItem(itemID)
  local out = {}
  for ahKey, db in pairs(MidasDB.prices or {}) do
    local rec = db[itemID]
    if rec then out[#out + 1] = { key = ahKey, label = ns.AHLabel(ahKey), rec = rec, mv = ns.MarketValue(rec.h) } end
  end
  table.sort(out, function(a, b) return a.rec.t > b.rec.t end)
  return out
end

-- One-time backfill of the price DB from scans already stored in MidasDB.scans.
local f = CreateFrame("Frame")
f:RegisterEvent("PLAYER_LOGIN")
f:SetScript("OnEvent", function()
  local server = (UnitGUID("player") or ""):match("^Player%-(%d+)%-")
  if server then MidasDB.serverID = server end
  -- One-time migration (keyVersion 2): earlier keys embedded a layer id or "?" instead of the
  -- real server id, so the same AH was split across several keys. Merge them under this server.
  if server and MidasDB.prices and (MidasDB.keyVersion or 1) < 2 then
    local function fix(key) return server .. (key:match("^[^|]*(|.*)$") or "") end
    local merged = {}
    for key, db in pairs(MidasDB.prices) do
      local good = fix(key)
      local dst = merged[good]
      if not dst then merged[good] = db
      else
        for id, rec in pairs(db) do
          if not dst[id] or (rec.t or 0) > (dst[id].t or 0) then dst[id] = rec end
        end
      end
    end
    MidasDB.prices = merged
    local ls = {}
    for key, v in pairs(MidasDB.lastScan or {}) do
      local good = fix(key)
      ls[good] = ls[good] or {}
      for mode, t in pairs(v) do
        if type(t) == "number" then
          if t > (ls[good][mode] or 0) then ls[good][mode] = t end
        else ls[good][mode] = t end
      end
    end
    MidasDB.lastScan = ls
    if MidasDB.activeAH then MidasDB.activeAH = fix(MidasDB.activeAH) end
    MidasDB.keyVersion = 2
  end
  if MidasDB.prices or not MidasDB.scans then return end
  local n = 0
  for _, scan in ipairs(MidasDB.scans) do
    if scan.ctx then
    ns.UpdatePrices(ns.RealmKeyFor(scan.ctx), scan.items, scan.time)
    n = n + 1 end
  end
  if n > 0 then ns.Print(("built price DB from %d saved scans"):format(n)) end
end)
