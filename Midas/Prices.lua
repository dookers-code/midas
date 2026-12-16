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

-- Market value looks at the last week only: 14 samples 6 hours apart can reach back weeks, and then a
-- price that crashed (Craftsman's Writs in December 2026) kept its old value for days. The week is counted
-- back from the item's newest sample, not from today, so an item you haven't scanned lately keeps the value
-- of its last week. Fewer than 3 samples in it: the newest 3 instead. A sample without a time counts as old.
-- The tools/portal.py and rust/midas-core (prices.rs) versions follow the same rule.
ns.MV_WINDOW = 7 * 86400
ns.MV_MIN_RECENT = 3

-- The samples market value is taken from: h = rec.h, ht = rec.ht (times; may have holes, or be nil).
function ns.RecentSamples(h, ht)
  if not h then return {} end
  local n = #h
  local newest
  if ht then
    for i = 1, n do
      local t = ht[i]
      if t and (not newest or t > newest) then newest = t end
    end
  end
  if not newest then return h end   -- no times at all: every sample, as before
  local keep = {}
  for i = 1, n do
    local t = ht[i]
    if t and t >= newest - ns.MV_WINDOW then keep[#keep + 1] = h[i] end
  end
  if #keep >= ns.MV_MIN_RECENT then return keep end
  keep = {}
  for i = math.max(1, n - ns.MV_MIN_RECENT + 1), n do keep[#keep + 1] = h[i] end
  return keep
end

-- Robust market value: ignore samples far from the median (one-off crashes or spikes), average the rest.
-- With `ht` (the samples' times), only the recent ones count: see ns.RecentSamples.
function ns.MarketValue(h, ht)
  if ht then h = ns.RecentSamples(h, ht) end
  if not h or #h == 0 then return nil end
  if #h < 3 then local s = 0 for _, v in ipairs(h) do s = s + v end return s / #h end
  local med = median(h)
  local sum, n = 0, 0
  for _, v in ipairs(h) do
    if v <= med * 2 and v >= med / 2 then sum = sum + v; n = n + 1 end
  end
  return n > 0 and sum / n or med
end

-- Market value over the last `days` before the item's newest sample (same rule as ns.MarketValue, on those
-- samples only). Returns the value and how many samples went into it; nil without timed samples in the window.
function ns.MarketOver(rec, days)
  local h, ht = rec and rec.h, rec and rec.ht
  if not h or not ht then return nil end
  local newest
  for i = 1, #h do
    local t = ht[i]
    if t and (not newest or t > newest) then newest = t end
  end
  if not newest then return nil end
  local keep = {}
  for i = 1, #h do
    local t = ht[i]
    if t and t >= newest - days * 86400 then keep[#keep + 1] = h[i] end
  end
  if #keep == 0 then return nil end
  return ns.MarketValue(keep), #keep
end

-- The last 3 days against the last 7: percent change, the 3-day and the 7-day value. nil unless the 7 days hold
-- samples older than the 3 (otherwise they are the same samples and nothing is compared).
function ns.MarketCompare(rec)
  local short, ns3 = ns.MarketOver(rec, 3)
  local long, ns7 = ns.MarketOver(rec, 7)
  if not short or not long or long <= 0 or ns7 <= ns3 then return nil end
  return (short / long - 1) * 100, short, long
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
ns.BARGAIN_MIN_SAMPLES = 3   -- recent samples needed: with fewer the market value is a plain average, too easily wrong
ns.BARGAIN_MAX = 50          -- the list keeps the deepest discounts only
ns.BARGAIN_LATELY = 3        -- "lately": the median of the newest 3 samples

-- Item quality (0 grey, 1 white, 2 green...): from full scans (MidasDB.quality), else the client's item cache.
-- nil while neither knows.
function ns.ItemQuality(id)
  local q = MidasDB.quality and MidasDB.quality[id]
  if q then return q end
  if C_Item and C_Item.GetItemInfo then
    local ok, _, _, quality = pcall(C_Item.GetItemInfo, id)
    if ok and type(quality) == "number" then
      MidasDB.quality = MidasDB.quality or {}
      MidasDB.quality[id] = quality
      return quality
    end
  end
  return nil
end

-- items: { [itemID] = { lowest, quantity, auctions } } from a scan; db: MidasDB.prices[ahKey] before the scan
-- updates it; pct: how far under market value (50 = half price or less). Returns { { id, p, mv, q, off } },
-- deepest discount first; `off` is the share under market (0.6 = 60% under), `lately` the median of the newest
-- samples.
--
-- A bargain is a cheap listing in a steady market, not a market that fell. So the lowest must also be `pct`
-- under the price lately, and the price lately must not already be under half the market value: when it is,
-- the item crashed (the Craftsman's Writs of December 2026 kept looking 99% off for days). Grey items are left
-- out too: vendor junk, listed by whoever, at whatever price.
function ns.FindBargains(items, db, pct)
  local out = {}
  if not (db and pct and pct > 0) then return out end
  local limit = 1 - pct / 100
  for id, row in pairs(items) do
    local rec = db[id]
    local h = rec and rec.h
    local recent = h and ns.RecentSamples(h, rec.ht)
    local mv = recent and #recent >= ns.BARGAIN_MIN_SAMPLES and ns.MarketValue(recent)
    local p = row[1]
    if mv and mv >= ns.BARGAIN_MIN_MV and p and p > 0 and p <= mv * limit and ns.ItemQuality(id) ~= 0 then
      local last = {}
      for i = math.max(1, #h - ns.BARGAIN_LATELY + 1), #h do last[#last + 1] = h[i] end
      local lately = median(last)
      if lately and p <= lately * limit and lately >= mv / 2 then
        out[#out + 1] = { id = id, p = p, mv = mv, lately = lately, q = row[2] or 0, off = 1 - p / mv }
      end
    end
  end
  table.sort(out, function(a, b)
    if a.off ~= b.off then return a.off > b.off end
    return a.id < b.id
  end)
  for i = #out, ns.BARGAIN_MAX + 1, -1 do out[i] = nil end
  return out
end

-- What buying several costs (#22). "Lowest" is the single cheapest listing; buying 20 can cost far more.
-- A full scan sees every auction, so it records, per item, the average price each when buying the cheapest
-- 1, 5, 20 and 100: MidasDB.depth[ahKey] = { t = scan time, items = { [itemID] = { e1, e5, e20, e100 } } }.
-- 0 means the AH didn't have that many. Four numbers per item, not the whole ladder: the ladder of every item
-- would add megabytes to Midas.lua.
ns.DEPTH_N = { 1, 5, 20, 100 }

-- prices, counts: one unit price and quantity per auction, in any order. Returns { e1, e5, e20, e100 } (or one
-- number per amount in `need`, ascending), each the average unit price (rounded copper) of the cheapest N
-- units, or 0 when there aren't N.
function ns.DepthOf(prices, counts, need)
  need = need or ns.DEPTH_N
  local idx = {}
  for i = 1, #prices do idx[i] = i end
  table.sort(idx, function(a, b) return prices[a] < prices[b] end)
  local out, k = {}, 1
  local have, cost = 0, 0
  for _, i in ipairs(idx) do
    local p, c = prices[i], counts[i]
    -- this auction may complete several of the amounts (one auction of 200 fills 1, 5, 20 and 100)
    while k <= #need and have + c >= need[k] do
      out[k] = math.floor((cost + (need[k] - have) * p) / need[k] + 0.5)
      k = k + 1
    end
    if k > #need then break end
    have, cost = have + c, cost + c * p
  end
  for j = k, #need do out[j] = 0 end
  return out
end

function ns.SetDepth(ahKey, items, now)
  MidasDB.depth = MidasDB.depth or {}
  MidasDB.depth[ahKey] = { t = now, items = items }
end

ns.LIVE_LADDER_AGE = 3600   -- a live search's listings this fresh beat the last full scan (as on the Craft tab)

-- What buying n costs each on ahKey right now, as well as Midas knows: from listings searched live within
-- the hour when they reach n (Shopping and Post keep the cheapest 15), else from the last full scan (n must be
-- one of DEPTH_N there). Returns each, the lowest single price from the same source, "live" or "scan", and its
-- time; nil when neither knows.
function ns.BuyEach(ahKey, id, n, now)
  now = now or time()
  local ls = MidasDB.listings and MidasDB.listings[ahKey] and MidasDB.listings[ahKey][id]
  if ls and ls.l and ls.t and now - ls.t < ns.LIVE_LADDER_AGE and #ls.l > 0 then
    local prices, counts = {}, {}
    for i, l in ipairs(ls.l) do prices[i], counts[i] = l.p, l.q or 1 end
    local d = ns.DepthOf(prices, counts, { 1, n })
    if d[2] > 0 then return d[2], d[1], "live", ls.t end
  end
  local dp = MidasDB.depth and MidasDB.depth[ahKey]
  local row = dp and dp.items and dp.items[id]
  if row then
    for k, want in ipairs(ns.DEPTH_N) do
      if want == n and (row[k] or 0) > 0 then return row[k], row[1], "scan", dp.t end
    end
  end
  return nil
end

local COIN = {
  g = "|TInterface\\MoneyFrame\\UI-GoldIcon:0:0:2:0|t",
  s = "|TInterface\\MoneyFrame\\UI-SilverIcon:0:0:2:0|t",
  c = "|TInterface\\MoneyFrame\\UI-CopperIcon:0:0:2:0|t",
}

-- 123456 -> "12<gold icon> 34<silver icon> 56<copper icon>", or "12g 34s 56c" in colour when the
-- "moneyIcons" setting is off. (Edit boxes use ns.Post.FormatPlain instead: icons can't be typed.)
local function money(c, short)
  if not c then return "?" end
  c = math.floor(c + 0.5)
  if short and c >= 10000 then c = math.floor(c / 100 + 0.5) * 100 end   -- to the nearest silver
  local g, s, cp = math.floor(c / 10000), math.floor(c / 100) % 100, c % 100
  local icons = ns.S and ns.S("moneyIcons")
  local G, S, Cc = "|cffffd100g|r", "|cffc0c0c0s|r", "|cffeda55fc|r"
  if icons then G, S, Cc = COIN.g, COIN.s, COIN.c end
  local out = {}
  if g > 0 then out[#out + 1] = g .. G end
  if short and g > 0 then   -- 11g 24s, 9700g: no copper, and no "0s"
    if s > 0 then out[#out + 1] = s .. S end
    return table.concat(out, " ")
  end
  if g > 0 or s > 0 then out[#out + 1] = s .. S end
  out[#out + 1] = cp .. Cc
  return table.concat(out, " ")
end

-- Exact: 11g 24s 9c. For prices you act on (post price, purchase cost, detail panes, tooltips).
function ns.Money(c) return money(c, false) end

-- Short, for lists: from 1g up, rounded to the silver (11g 24s; 9700g). Under 1g it is exact.
function ns.MoneyShort(c) return money(c, true) end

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
    if rec then out[#out + 1] = { key = ahKey, label = ns.AHLabel(ahKey), rec = rec, mv = ns.MarketValue(rec.h, rec.ht) } end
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
