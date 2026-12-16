local _, ns = ...

-- The ledger: what each character bought, posted, cancelled and sold, so profit can use what was really
-- paid. Per character: MidasDB.ledger[playerGUID] = { entry, ... }, oldest first (shape in docs/ARCHITECTURE.md).
--   buy     a Midas purchase the game confirmed (COMMODITY_PURCHASE_SUCCEEDED); single items: `unsure`
--   post    a post the game confirmed (the items left the bags)
--   cancel  a cancel the game confirmed (from My auctions)
--   sale    an "auction successful" mail, read from its invoice while the mailbox is open
-- Nothing here is a protected call. Purchases made outside Midas are not seen (yet).
local L = {}
ns.Ledger = L

L.KEEP = 5000            -- entries kept per character (the desktop app archives them)
L.MAIL_DAYS = 30         -- how long AH mail lasts: estimates when a sale mail was sent (checked by the probe)
L.SAME_MAIL = 15 * 60    -- two readings of one sale mail estimate its send time within this

local function guid() return UnitGUID and UnitGUID("player") end

function L.Log(msg)
  MidasDB.ledgerLog = MidasDB.ledgerLog or {}
  table.insert(MidasDB.ledgerLog, date("%m-%d %H:%M:%S ") .. msg)
  while #MidasDB.ledgerLog > 60 do table.remove(MidasDB.ledgerLog, 1) end
end

function L.List(g)
  g = g or guid()
  if not g then return {} end
  MidasDB.ledger = MidasDB.ledger or {}
  MidasDB.ledger[g] = MidasDB.ledger[g] or {}
  return MidasDB.ledger[g]
end

local function ahKey()
  return (ns.IsAHOpen and ns.IsAHOpen() and ns.CurrentAHKey and ns.CurrentAHKey()) or MidasDB.activeAH
end

-- Add one entry. `e.k` is the kind; `t` and `ah` are filled in when missing.
function L.Add(e, now)
  local list = L.List()
  e.t = e.t or now or time()
  e.ah = e.ah or ahKey()
  list[#list + 1] = e
  while #list > L.KEEP do table.remove(list, 1) end
  L.Log(("%s %s x%s %s"):format(e.k, e.n or tostring(e.id), tostring(e.q or "?"), tostring(e.tot or e.u or "")))
  return e
end

function L.Bought(id, name, qty, total, unsure)
  if not id then return end
  qty = qty or 1
  return L.Add({ k = "buy", id = id, n = name, q = qty, tot = total,
                 u = total and qty > 0 and math.floor(total / qty + 0.5) or nil, unsure = unsure or nil })
end

-- `duration` is the game's duration index (1/2/3), as posted.
function L.Posted(id, name, qty, unit, deposit, duration)
  if not id then return end
  return L.Add({ k = "post", id = id, n = name, q = qty, u = unit, tot = unit and qty and unit * qty or nil,
                 dep = deposit, dur = duration })
end

function L.Cancelled(id, qty, price)
  if not id then return end
  return L.Add({ k = "cancel", id = id, n = ns.ItemName and ns.ItemName(id) or nil, q = qty, u = price })
end

-- Sales from the mailbox ------------------------------------------------------------------------------

-- Item ID by name, from the names Midas has seen. nil if unknown (the name is kept either way).
local function idByName(name)
  if not name then return nil end
  for id, n in pairs(MidasDB.names or {}) do if n == name then return id end end
  if C_Item and C_Item.GetItemInfoInstant then
    local id = C_Item.GetItemInfoInstant(name)
    if type(id) == "number" then return id end
  end
end

-- One sale invoice as plain data, or nil. Invoice values: invoiceType, itemName, playerName, bid, buyout,
-- deposit, consignment (the AH cut), moneyDelay, etaHour, etaMin, count. Header: ..., money (what the mail
-- pays), COD, daysLeft.
function L.ReadSale(i, now)
  if not (GetInboxInvoiceInfo and GetInboxHeaderInfo) then return nil end
  local kind, item, _, bid, buyout, deposit, cut, _, _, _, count = GetInboxInvoiceInfo(i)
  if kind ~= "seller" or not item then return nil end
  local _, _, _, _, money, _, daysLeft = GetInboxHeaderInfo(i)
  -- On this client a buyer invoice had bid = the price paid and buyout = 1 (a flag, not a price; seen
  -- 2026-12-15), so the larger of the two is the amount whichever way a client fills them in.
  local gross = math.max(tonumber(bid) or 0, tonumber(buyout) or 0)
  return {
    k = "sale", n = item, id = idByName(item), q = count or 1, tot = gross, cut = cut, dep = deposit,
    net = money,
    -- daysLeft counts down from MAIL_DAYS, so it says when the mail was sent (to within its precision)
    t = daysLeft and math.floor(now - (L.MAIL_DAYS - daysLeft) * 86400) or now,
  }
end

-- Is this sale already recorded? Same item, amount and price, sent within SAME_MAIL. `used` keeps one
-- recorded sale from matching two mails read in the same pass.
local function known(list, sale, used)
  for i = #list, 1, -1 do
    local e = list[i]
    if e.k == "sale" and not used[e] and e.n == sale.n and e.q == sale.q and e.tot == sale.tot
        and math.abs((e.t or 0) - sale.t) <= L.SAME_MAIL then
      used[e] = true
      return true
    end
    if (sale.t - (e.t or 0)) > (L.MAIL_DAYS + 1) * 86400 then break end   -- older than any mail can be
  end
  return false
end

-- Read every sale invoice in the inbox and add the new ones. Returns how many were added.
function L.ReadMail(now)
  now = now or time()
  if not GetInboxNumItems then return 0 end
  local list, used, added = L.List(), {}, 0
  for i = 1, GetInboxNumItems() or 0 do
    local ok, sale = pcall(L.ReadSale, i, now)
    if not ok then L.Log("reading mail " .. i .. " failed: " .. tostring(sale))
    elseif sale and not known(list, sale, used) then
      used[L.Add(sale)] = true
      added = added + 1
    end
  end
  return added
end

-- Raw answers from the first few mails, so what this client returns can be checked (`/reload`, then read
-- MidasDB.probe.invoice). Rewritten at most once an hour.
function L.Probe(now)
  now = now or time()
  MidasDB.probe = MidasDB.probe or {}
  local p = MidasDB.probe.invoice
  if p and now - (p.t or 0) < 3600 then return end
  p = { t = now, invoiceApi = GetInboxInvoiceInfo and true or false, mails = {} }
  for i = 1, math.min(GetInboxNumItems and GetInboxNumItems() or 0, 5) do
    local h = { pcall(GetInboxHeaderInfo, i) }
    local inv = GetInboxInvoiceInfo and { pcall(GetInboxInvoiceInfo, i) } or nil
    -- packageIcon, stationeryIcon, sender, subject, money, COD, daysLeft, itemCount, ...
    p.mails[i] = { sender = h[4], subject = h[5], money = h[6], daysLeft = h[8], itemCount = h[9],
                   invoice = inv and { unpack(inv, 2, 13) } or nil }
  end
  MidasDB.probe.invoice = p
end

-- Events -----------------------------------------------------------------------------------------------
local mailOpen = false
local f = CreateFrame("Frame")
local handlers = {
  MAIL_SHOW = function() mailOpen = true end,
  MAIL_CLOSED = function() mailOpen = false end,
  MAIL_INBOX_UPDATE = function()
    if not mailOpen then return end
    pcall(L.Probe)
    local n = L.ReadMail()
    if n > 0 and ns.Print then ns.Print(("ledger: %d new sale%s from the mailbox"):format(n, n == 1 and "" or "s")) end
  end,
}
L.handlers = handlers   -- for the tests
for ev in pairs(handlers) do pcall(f.RegisterEvent, f, ev) end
f:SetScript("OnEvent", function(_, ev, ...)
  local ok, err = pcall(handlers[ev], ...)
  if not ok then L.Log(ev .. " failed: " .. tostring(err)) end
end)
