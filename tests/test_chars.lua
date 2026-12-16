-- Run with: lua5.1 tests/test_chars.lua   (from the repo root)
local ns = {}
local frame
_G.CreateFrame = function()
  frame = { events = {}, RegisterEvent = function(self, ev) self.events[ev] = true end,
            SetScript = function(self, _, h) self.onEvent = h end }
  return frame
end
_G.MidasDB = {}
local clock = 1700000000
_G.time = function() return clock end
_G.date = os.date
ns.Money = function(c) return tostring(c) .. "c" end
ns.Ago = function() return "just now" end

local guid = "Player-6933-0ABC"
_G.UnitGUID = function(u) return u == "player" and guid or nil end
_G.UnitName = function() return "Goldie" end
_G.UnitClass = function() return "Mage", "MAGE" end
_G.UnitRace = function() return "Gnome", "Gnome" end
_G.UnitFactionGroup = function() return "Alliance" end
_G.UnitLevel = function() return 42 end
local money = 123456
_G.GetMoney = function() return money end

-- containers: bag 0 has Peacebloom x20 + x5 and an empty slot, bag 1 a soulbound item; bank (-1) and bank bag 5
local containers = {
  [0] = { { itemID = 10, stackCount = 20 }, false, { itemID = 10, stackCount = 5 } },
  [1] = { { itemID = 99, stackCount = 1, isBound = true } },
  [-1] = { { itemID = 11, stackCount = 7 } },
  [5] = { { itemID = 10, stackCount = 100 } },
}
_G.C_Container = {
  GetContainerNumSlots = function(b) return containers[b] and #containers[b] or 0 end,
  GetContainerItemInfo = function(b, s) local v = containers[b] and containers[b][s]; return v or nil end,
}
_G.NUM_BAG_SLOTS, _G.NUM_BANKBAGSLOTS = 4, 6

-- mail: (1) 50g and two attachments, (2) a COD item (COD amount must not count), (3) text only
local inbox = {
  { header = { "i", "s", "Bob", "hi", 500000, 0, 3, 2 }, items = { [1] = { "Peacebloom", 10, "t", 3 }, [4] = { "Silverleaf", 11, "t", 2 } } },
  { header = { "i", "s", "Ann", "cod", 0, 9999, 3, 1 }, items = { [1] = { "Silverleaf", 11, "t", 1 } } },
  { header = { "i", "s", "Al", "note", 0, 0, 3, nil }, items = {} },
}
_G.GetInboxNumItems = function() return #inbox end
_G.GetInboxHeaderInfo = function(i) return unpack(inbox[i].header) end
_G.GetInboxItem = function(i, a) local v = inbox[i].items[a]; if v then return unpack(v) end end
_G.ATTACHMENTS_MAX_RECEIVE = 12

-- owned auctions: status 0 = active, 1 = sold
local owned = {
  { auctionID = 1, itemKey = { itemID = 10 }, quantity = 20, buyoutAmount = 50, status = 0 },
  { auctionID = 2, itemKey = { itemID = 11 }, quantity = 1, buyoutAmount = 900, status = 1 },
}
local queried = 0
local ahReady = true
_G.C_AuctionHouse = {
  GetOwnedAuctions = function() return owned end,
  QueryOwnedAuctions = function() queried = queried + 1 end,
  IsThrottledMessageSystemReady = function() return ahReady end,
}
local timers = {}
_G.C_Timer = { After = function(_, fn) timers[#timers + 1] = fn end }
local ahOpen, scanning = true, false
ns.IsAHOpen = function() return ahOpen end
ns.IsScanning = function() return scanning end

-- classic-style skill list
local skills = {
  { "Class Skills", true }, { "Frost", false, nil, 100, nil, nil, 210 },
  { "Professions", true }, { "Herbalism", false, nil, 150, nil, nil, 225 }, { "Alchemy", false, nil, 140, nil, nil, 150 },
  { "Secondary Skills", true }, { "Cooking", false, nil, 75, nil, nil, 150 },
  { "Weapon Skills", true }, { "Swords", false, nil, 200, nil, nil, 210 },
}
_G.GetNumSkillLines = function() return #skills end
_G.GetSkillLineInfo = function(i) return unpack(skills[i]) end

assert(loadfile("Midas/Chars.lua"))("Midas", ns)
local C = ns.Chars

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end
local function fire(ev, ...) frame.onEvent(frame, ev, ...) end

-- container ids
local bags = C.BagIDs()
check("bags are 0..NUM_BAG_SLOTS", #bags == 5 and bags[1] == 0 and bags[5] == 4)
local bank = C.BankIDs()
check("bank is the bank container plus the bank bags after the bags", bank[1] == -1 and bank[2] == 5 and bank[7] == 10 and #bank == 7)
_G.NUM_REAGENTBAG_SLOTS = 1
check("a reagent bag shifts the bank bags by one", C.BagIDs()[6] == 5 and C.BankIDs()[2] == 6)
_G.NUM_REAGENTBAG_SLOTS = nil

-- login snapshot
fire("PLAYER_LOGIN")
local rec = MidasDB.chars[guid]
check("a record is created under the player GUID", rec ~= nil)
check("who: name, server from the GUID, class/race files, faction, level",
  rec.name == "Goldie" and rec.server == "6933" and rec.class == "MAGE" and rec.race == "Gnome" and rec.faction == "Alliance" and rec.level == 42)
check("bags are counted per item across stacks (empty slots skipped)", rec.bags[10] == 25)
check("soulbound items are counted too", rec.bags[99] == 1)
check("bank bags are not part of the bags", rec.bags[11] == nil)
check("gold and the first gold sample", rec.money == 123456 and #rec.gold == 1 and rec.gold[1].m == 123456 and rec.gold[1].t == clock)
check("professions from the skill list: only Professions and Secondary Skills",
  #rec.profs == 3 and rec.profs[1].name == "Herbalism" and rec.profs[1].rank == 150 and rec.profs[1].max == 225 and rec.profs[3].name == "Cooking")
check("seen.bags and updated are set", rec.seen.bags == clock and rec.updated == clock)
check("bank, mail and auctions are not read at login", rec.bank == nil and rec.mail == nil and rec.auctions == nil)

-- newer clients: GetProfessions
_G.GetProfessions = function() return 3, nil, 7 end    -- prof1, prof2 (none), archaeology, ...
_G.GetProfessionInfo = function(i) return ({ [3] = { "Mining", 0, 60, 75 }, [7] = { "Fishing", 0, 10, 75 } })[i][1], 0,
  ({ [3] = 60, [7] = 10 })[i], 75 end
local p = C.ReadProfessions()
check("GetProfessions skips missing slots", #p == 2 and p[1].name == "Mining" and p[1].rank == 60 and p[2].name == "Fishing")
_G.GetProfessions, _G.GetProfessionInfo = nil, nil

-- gold history rules
local r = { gold = {} }
local H, D = 3600, 86400
C.RecordGold(r, 100, 0)
C.RecordGold(r, 150, 30 * 60)
check("within an hour the newest sample replaces the last", #r.gold == 1 and r.gold[1].m == 150 and r.gold[1].t == 30 * 60)
C.RecordGold(r, 150, 5 * H)
check("an unchanged amount is not written again the same day", #r.gold == 1)
C.RecordGold(r, 150, 30 * 60 + D + 1)
check("an unchanged amount is written again after a day", #r.gold == 2)
C.RecordGold(r, 175, 30 * 60 + D + 2 * H)
check("a changed amount after an hour is a new sample", #r.gold == 3 and r.gold[3].m == 175 and r.money == 175)
local big = { gold = {} }
for i = 1, C.GOLD_KEEP + 5 do C.RecordGold(big, i, i * 2 * H) end
check("gold history is capped, oldest dropped", #big.gold == C.GOLD_KEEP and big.gold[1].m == 6 and big.gold[C.GOLD_KEEP].m == C.GOLD_KEEP + 5)

-- money changes
clock = clock + 2 * H
money = 200000
fire("PLAYER_MONEY")
check("PLAYER_MONEY records gold", rec.money == 200000 and #rec.gold == 2)

-- bank
fire("BAG_UPDATE_DELAYED")
check("bag updates with the bank closed don't read the bank", rec.bank == nil)
fire("BANKFRAME_OPENED")
check("bank: bank container and bank bags", rec.bank[11] == 7 and rec.bank[10] == 100 and rec.seen.bank == clock)
containers[-1][1].stackCount = 3
fire("BAG_UPDATE_DELAYED")
check("bag updates while the bank is open re-read it", rec.bank[11] == 3)
fire("BANKFRAME_CLOSED")
containers[-1][1].stackCount = 1
fire("BAG_UPDATE_DELAYED")
check("after closing, the last bank contents stay", rec.bank[11] == 3)

-- mail
fire("MAIL_INBOX_UPDATE")
check("inbox updates with the mailbox closed are ignored", rec.mail == nil)
fire("MAIL_SHOW")
fire("MAIL_INBOX_UPDATE")
check("mail attachments counted per item (any attachment slot)", rec.mail[10] == 3 and rec.mail[11] == 3)
check("mail gold counts sent money, not COD charges", rec.mailGold == 500000)
check("seen.mail is set", rec.seen.mail == clock)
fire("MAIL_CLOSED")

-- auctions
fire("OWNED_AUCTIONS_UPDATED")
check("auctions: one row each with item, quantity, buyout",
  #rec.auctions == 2 and rec.auctions[1].id == 10 and rec.auctions[1].q == 20 and rec.auctions[1].p == 50)
check("sold auctions are flagged, active ones are not", rec.auctions[1].sold == nil and rec.auctions[2].sold == true)

-- asking the AH for your auctions
fire("AUCTION_HOUSE_SHOW")
check("opening the AH schedules the request instead of asking at once", queried == 0 and #timers == 1)
scanning = true; timers[1]()
check("no request while a scan runs", queried == 0)
scanning = false; ahReady = false; timers[1]()
check("no request while the throttle is busy", queried == 0)
ahReady = true; ahOpen = false; timers[1]()
check("no request once the AH has closed", queried == 0)
ahOpen = true; timers[1]()
check("otherwise the request is sent", queried == 1)

-- bags follow bag changes, with the bank closed too
containers[0][1].stackCount = 30
fire("BAG_UPDATE_DELAYED")
check("bag changes re-read the bags", rec.bags[10] == 35)

-- logout when the game no longer shows bags or gold (seen in game: gold 0 and empty bags saved)
local realSlots = C_Container.GetContainerNumSlots
C_Container.GetContainerNumSlots = function() return 0 end
money = 0
clock = clock + 2 * H
local samples = #rec.gold
fire("PLAYER_LOGOUT")
check("logout with an unloaded backpack keeps the last bags", rec.bags[10] == 35 and rec.bags[99] == 1)
check("logout reading 0 gold keeps the known gold and adds no sample", rec.money == 200000 and #rec.gold == samples)
check("the skipped reads are logged", MidasDB.charLog[#MidasDB.charLog]:find("logout: gold skipped") ~= nil
  and MidasDB.charLog[#MidasDB.charLog]:find("bags not loaded, kept") ~= nil)
fire("PLAYER_LOGIN")
check("the same at login", rec.money == 200000 and rec.bags[10] == 35)
C_Container.GetContainerNumSlots = realSlots
money = 210000
fire("PLAYER_ENTERING_WORLD")
check("once the world has loaded, bags and gold are read", rec.money == 210000 and rec.bags[10] == 35 and rec.seen.bags == clock)
check("a good read is logged with what it found", MidasDB.charLog[#MidasDB.charLog]:find("world: gold 210000, bags 2 items in 4 slots") ~= nil)
money = 0
fire("PLAYER_MONEY")
check("spending everything during play is real: 0 is recorded", rec.money == 0)
money = 210000
fire("PLAYER_MONEY")
_G.GetMoney = function() return "secret" end
fire("PLAYER_LOGOUT")
check("a gold value that isn't a number is skipped", rec.money == 210000 and MidasDB.charLog[#MidasDB.charLog]:find("GetMoney gave a string") ~= nil)
_G.GetMoney = function() return money end
check("the snapshot frame listens for loading screens", frame.events.PLAYER_ENTERING_WORLD)

-- a failing read is logged and doesn't stop the others
local realInbox = _G.GetInboxHeaderInfo
_G.GetInboxHeaderInfo = function() error("boom") end
fire("MAIL_SHOW"); fire("MAIL_INBOX_UPDATE"); fire("MAIL_CLOSED")
check("a failed mail read is logged", MidasDB.charLog and MidasDB.charLog[#MidasDB.charLog]:find("mail failed") ~= nil)
check("a failed mail read keeps the previous mail", rec.mail[10] == 3)
_G.GetInboxHeaderInfo = realInbox

-- a second character is a second record
guid = "Player-6933-0DEF"
_G.UnitName = function() return "Alty" end
money = 5
fire("PLAYER_LOGOUT")
local n = 0
for _ in pairs(MidasDB.chars) do n = n + 1 end
check("each character gets its own record", n == 2 and MidasDB.chars[guid].name == "Alty")
local lines = C.Lines()
check("/midas chars lists richest first and a total", lines[1]:find("^Goldie") and lines[2]:find("^Alty") and lines[3] == "2 characters, 210005c in total")

-- no GUID yet: nothing happens
_G.UnitGUID = function() return nil end
check("no GUID, no snapshot", C.Snapshot("self") == nil)

check("every handled event is registered", frame.events.PLAYER_LOGOUT and frame.events.OWNED_AUCTIONS_UPDATED and frame.events.MAIL_INBOX_UPDATE)

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
