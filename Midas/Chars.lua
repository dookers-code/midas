local _, ns = ...

-- Character snapshots: what each of your characters owns, for the desktop app's character pages
-- (gold across alts, "where is my Peacebloom?"). SavedVariables are account-wide, so one table
-- holds every character: MidasDB.chars[playerGUID] (shape in docs/ARCHITECTURE.md).
--
-- Each place is recorded when the game lets us see it and kept until the next visit:
--   bags, gold, professions  at login, logout (and /reload) and when gold changes
--   bank                     while the bank is open
--   mail                     while the mailbox is open
--   auctions                 whenever the auction house reports your auctions
-- Nothing here is a protected call; asking for your auctions is an ordinary throttled query.
local C = {}
ns.Chars = C

local HOUR, DAY = 3600, 86400
C.GOLD_KEEP = 400   -- gold history samples kept per character

-- Small capped log; read it from SavedVariables when a snapshot looks wrong.
function C.Log(msg)
  MidasDB.charLog = MidasDB.charLog or {}
  table.insert(MidasDB.charLog, date("%m-%d %H:%M:%S ") .. msg)
  while #MidasDB.charLog > 40 do table.remove(MidasDB.charLog, 1) end
end

-- Run one snapshot step; an error is logged instead of stopping the others (or the logout).
local function safely(what, fn, ...)
  local ok, err = pcall(fn, ...)
  if not ok then C.Log(what .. " failed: " .. tostring(err)) end
  return ok
end

-- The record for the logged-in character, created on first use. nil if the GUID isn't known yet.
function C.Current()
  local guid = UnitGUID and UnitGUID("player")
  if not guid then return nil end
  MidasDB.chars = MidasDB.chars or {}
  local rec = MidasDB.chars[guid]
  if not rec then
    rec = { gold = {} }
    MidasDB.chars[guid] = rec
  end
  return rec
end

-- Who the character is. GetRealmName() is empty on this client, so the server id from the GUID stands in.
function C.ReadInfo(rec)
  rec.name = UnitName and UnitName("player") or rec.name
  rec.server = (UnitGUID("player") or ""):match("^Player%-(%d+)%-") or rec.server
  if UnitClass then local _, file = UnitClass("player"); rec.class = file or rec.class end
  if UnitRace then local _, file = UnitRace("player"); rec.race = file or rec.race end
  rec.faction = UnitFactionGroup and UnitFactionGroup("player") or rec.faction
  rec.level = UnitLevel and UnitLevel("player") or rec.level
end

-- Container ids. The constants differ between clients (a reagent bag exists on some), so they are read
-- from the game when present; `/midas probe` records them so the defaults can be checked.
function C.BagIDs()
  local last = (NUM_BAG_SLOTS or 4) + (NUM_REAGENTBAG_SLOTS or 0)
  local ids = {}
  for b = 0, last do ids[#ids + 1] = b end
  return ids
end

function C.BankIDs()
  local ids = { BANK_CONTAINER or -1 }
  local first = (NUM_BAG_SLOTS or 4) + (NUM_REAGENTBAG_SLOTS or 0) + 1
  for b = first, first + (NUM_BANKBAGSLOTS or 6) - 1 do ids[#ids + 1] = b end
  if REAGENTBANK_CONTAINER then ids[#ids + 1] = REAGENTBANK_CONTAINER end
  return ids
end

-- { [itemID] = count } over the given containers. Soulbound items are included: "where is it" wants them all.
function C.CountContainers(ids)
  local out = {}
  if not (C_Container and C_Container.GetContainerNumSlots) then return out end
  for _, bag in ipairs(ids) do
    for slot = 1, C_Container.GetContainerNumSlots(bag) or 0 do
      local info = C_Container.GetContainerItemInfo(bag, slot)
      if info and info.itemID then
        out[info.itemID] = (out[info.itemID] or 0) + (info.stackCount or 1)
      end
    end
  end
  return out
end

-- Gold history: one sample per hour at most (a newer one replaces it), and an unchanged amount is
-- only written again once a day, so the list stays short but still shows when the character was played.
function C.RecordGold(rec, money, now)
  rec.money = money
  rec.gold = rec.gold or {}
  local h = rec.gold
  local last = h[#h]
  if last and now - last.t < HOUR then
    last.t, last.m = now, money
  elseif last and last.m == money and now - last.t < DAY then
    return
  else
    h[#h + 1] = { t = now, m = money }
    while #h > C.GOLD_KEEP do table.remove(h, 1) end
  end
end

-- Professions. Newer clients have GetProfessions(); older ones list them in the skill window under
-- the "Professions" and "Secondary Skills" headers (English names: other client languages record nothing).
function C.ReadProfessions()
  local out = {}
  if GetProfessions and GetProfessionInfo then
    for _, idx in pairs({ GetProfessions() }) do
      local name, _, rank, max = GetProfessionInfo(idx)
      if name then out[#out + 1] = { name = name, rank = rank, max = max } end
    end
    return out
  end
  if GetNumSkillLines and GetSkillLineInfo then
    local wanted = { Professions = true, ["Secondary Skills"] = true }
    local inside = false
    for i = 1, GetNumSkillLines() do
      local name, isHeader, _, rank, _, _, max = GetSkillLineInfo(i)
      if isHeader then inside = wanted[name] or false
      elseif inside and name then out[#out + 1] = { name = name, rank = rank, max = max } end
    end
  end
  return out
end

-- Mail: attachments as { [itemID] = count } plus the gold waiting in the inbox (COD charges not included).
function C.ReadMail()
  local items, gold = {}, 0
  if not GetInboxNumItems then return items, gold end
  local maxAttach = ATTACHMENTS_MAX_RECEIVE or 16
  for i = 1, GetInboxNumItems() or 0 do
    -- packageIcon, stationeryIcon, sender, subject, money, CODAmount, daysLeft, itemCount, ...
    local _, _, _, _, money, _, _, itemCount = GetInboxHeaderInfo(i)
    gold = gold + (money or 0)
    if itemCount and itemCount ~= 0 and GetInboxItem then
      for a = 1, maxAttach do
        local name, itemID, _, count = GetInboxItem(i, a)
        if name and itemID then items[itemID] = (items[itemID] or 0) + (count or 1) end
      end
    end
  end
  return items, gold
end

-- Your auctions as the game reports them: { id, q, p, sold }. `p` is the game's buyoutAmount, kept as given
-- (per unit or per auction is unconfirmed for commodities), so the app can decide how to total it.
function C.ReadAuctions()
  local out = {}
  if not (C_AuctionHouse and C_AuctionHouse.GetOwnedAuctions) then return out end
  for _, a in ipairs(C_AuctionHouse.GetOwnedAuctions() or {}) do
    local id = a.itemKey and a.itemKey.itemID
    if id then
      out[#out + 1] = { id = id, q = a.quantity or 1, p = a.buyoutAmount or 0,
                        sold = (a.status ~= nil and a.status ~= 0) or nil }
    end
  end
  return out
end

-- One place at a time. `seen[place]` is when that place was last read, so stale data can be shown as such.
local function mark(rec, place, now) rec.seen = rec.seen or {}; rec.seen[place] = now; rec.updated = now end

function C.Snapshot(place, now)
  now = now or time()
  local rec = C.Current()
  if not rec then return nil end
  if place == "self" then
    safely("info", C.ReadInfo, rec)
    if GetMoney then safely("gold", C.RecordGold, rec, GetMoney(), now) end
    safely("bags", function() rec.bags = C.CountContainers(C.BagIDs()) end)
    safely("professions", function() rec.profs = C.ReadProfessions() end)
    mark(rec, "bags", now)
  elseif place == "gold" then
    if GetMoney then safely("gold", C.RecordGold, rec, GetMoney(), now) end
    rec.updated = now
  elseif place == "bank" then
    if safely("bank", function() rec.bank = C.CountContainers(C.BankIDs()) end) then mark(rec, "bank", now) end
  elseif place == "mail" then
    if safely("mail", function() rec.mail, rec.mailGold = C.ReadMail() end) then mark(rec, "mail", now) end
  elseif place == "auctions" then
    if safely("auctions", function() rec.auctions = C.ReadAuctions() end) then mark(rec, "auctions", now) end
  end
  return rec
end

-- Events ------------------------------------------------------------------------------------------------
local bankOpen, mailOpen = false, false

-- Ask the AH for your auctions a moment after it opens (it answers with OWNED_AUCTIONS_UPDATED). Skipped
-- while a scan runs or the throttle is busy, so it never competes with scanning.
local function askForAuctions()
  if not (ns.IsAHOpen and ns.IsAHOpen()) then return end
  if ns.IsScanning and ns.IsScanning() then return end
  local ah = C_AuctionHouse
  if not (ah and ah.QueryOwnedAuctions) then return end
  if ah.IsThrottledMessageSystemReady and not ah.IsThrottledMessageSystemReady() then return end
  ah.QueryOwnedAuctions({})
end

local handlers = {
  PLAYER_LOGIN = function() C.Snapshot("self") end,
  PLAYER_LOGOUT = function() C.Snapshot("self") end,   -- also fires on /reload, just before saving
  PLAYER_MONEY = function() C.Snapshot("gold") end,
  BANKFRAME_OPENED = function() bankOpen = true; C.Snapshot("bank") end,
  BANKFRAME_CLOSED = function() bankOpen = false end,
  PLAYERBANKSLOTS_CHANGED = function() if bankOpen then C.Snapshot("bank") end end,
  BAG_UPDATE_DELAYED = function() if bankOpen then C.Snapshot("bank") end end,
  MAIL_SHOW = function() mailOpen = true end,
  MAIL_CLOSED = function() mailOpen = false end,
  MAIL_INBOX_UPDATE = function() if mailOpen then C.Snapshot("mail") end end,
  OWNED_AUCTIONS_UPDATED = function() C.Snapshot("auctions") end,
  AUCTION_HOUSE_SHOW = function() if C_Timer then C_Timer.After(3, askForAuctions) end end,
}
C.handlers = handlers   -- for the tests

local f = CreateFrame("Frame")
for ev in pairs(handlers) do pcall(f.RegisterEvent, f, ev) end   -- an event unknown to this client must not break loading
f:SetScript("OnEvent", function(_, ev, ...)
  local h = handlers[ev]
  if h then safely(ev, h, ...) end
end)

-- `/midas chars`: every recorded character with gold and when it was last seen.
function C.Lines()
  local list, total = {}, 0
  for _, rec in pairs(MidasDB.chars or {}) do list[#list + 1] = rec; total = total + (rec.money or 0) end
  table.sort(list, function(a, b) return (a.money or 0) > (b.money or 0) end)
  local out = {}
  for _, rec in ipairs(list) do
    out[#out + 1] = ("%s (%s %s, %s): %s, seen %s"):format(rec.name or "?", tostring(rec.level or "?"),
      rec.class or "?", rec.faction or "?", ns.Money(rec.money or 0), rec.updated and ns.Ago(rec.updated) or "never")
  end
  out[#out + 1] = ("%d characters, %s in total"):format(#list, ns.Money(total))
  return out
end
