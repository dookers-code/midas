local _, ns = ...

-- The "to repost" list: auctions you cancelled from My auctions, waiting to be posted again.
-- A cancelled auction comes back by mail, so an entry stays until that item is posted from the Post tab
-- (or it is a week old). Per character: MidasDB.reposts[playerGUID] = { { id, qty, price, t }, ... }.
-- Nothing here makes a protected call; the Post tab's Post button still does the posting, one click each.
local R = {}
ns.Reposts = R

R.KEEP = 7 * 86400   -- forget entries older than a week

local function guid() return UnitGUID and UnitGUID("player") end

function R.List(g)
  g = g or guid()
  if not g then return {} end
  MidasDB.reposts = MidasDB.reposts or {}
  MidasDB.reposts[g] = MidasDB.reposts[g] or {}
  return MidasDB.reposts[g]
end

function R.Find(id, g)
  for i, e in ipairs(R.List(g)) do if e.id == id then return e, i end end
end

-- A cancel the game confirmed. Two cancels of the same item add up; the newer advice wins.
function R.Add(entry, now, g)
  if not (entry and entry.id and (entry.qty or 0) > 0) then return end
  now = now or time()
  local e = R.Find(entry.id, g)
  if e then
    e.qty = e.qty + entry.qty
    e.price = entry.price or e.price
    e.t = now
  else
    local list = R.List(g)
    list[#list + 1] = { id = entry.id, qty = entry.qty, price = entry.price, t = now }
  end
end

-- After a post: what was posted no longer needs reposting.
function R.Posted(id, qty, g)
  local e, i = R.Find(id, g)
  if not e then return end
  e.qty = e.qty - (qty or e.qty)
  if e.qty <= 0 then table.remove(R.List(g), i) end
end

function R.Remove(id, g)
  local _, i = R.Find(id, g)
  if i then table.remove(R.List(g), i) end
end

function R.Prune(now, g)
  now = now or time()
  local list = R.List(g)
  for i = #list, 1, -1 do
    if now - (list[i].t or 0) > R.KEEP then table.remove(list, i) end
  end
end

-- Entries with how many of each item are in the bags now, those in the bags first (they can be posted).
-- `inBags(id)` returns that count.
function R.Status(inBags, g)
  local out = {}
  for _, e in ipairs(R.List(g)) do
    out[#out + 1] = { id = e.id, qty = e.qty, price = e.price, t = e.t, have = inBags(e.id) or 0 }
  end
  table.sort(out, function(a, b)
    if (a.have > 0) ~= (b.have > 0) then return a.have > 0 end
    return (a.t or 0) < (b.t or 0)
  end)
  return out
end

-- Cancels clicked but not yet confirmed, by auction ID. Confirmed when the game says AUCTION_CANCELED for
-- that ID, or when the auction is no longer among yours; one that is still listed a minute later failed.
R.pending = {}
R.PENDING_WAIT = 60

function R.Clicked(auctionID, entry, now)
  if auctionID then R.pending[auctionID] = { entry = entry, t = now or time() } end
end

function R.Confirm(auctionID, now)
  local p = auctionID and R.pending[auctionID]
  if not p then return false end
  R.pending[auctionID] = nil
  R.Add(p.entry, now)
  local e = p.entry or {}
  if ns.Ledger then pcall(ns.Ledger.Cancelled, e.id, e.qty, e.price) end
  return true
end

-- `owned` = { [auctionID] = true } for every auction you still have.
function R.Reconcile(owned, now)
  now = now or time()
  for id, p in pairs(R.pending) do
    if not owned[id] then R.Confirm(id, now)
    elseif now - p.t > R.PENDING_WAIT then R.pending[id] = nil end
  end
end
