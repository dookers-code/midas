-- Run with: lua5.1 tests/test_ledger.lua   (from the repo root)
local ns = {}
local frame
_G.CreateFrame = function()
  frame = { events = {}, RegisterEvent = function(self, ev) self.events[ev] = true end,
            SetScript = function(self, _, h) self.onEvent = h end }
  return frame
end
_G.MidasDB = { names = { [13444] = "Major Mana Potion" }, activeAH = "6933|1|Alliance" }
local clock = 1700000000
_G.time = function() return clock end
_G.date = os.date
_G.UnitGUID = function(u) return u == "player" and "Player-6933-0ABC" or nil end
ns.ItemName = function(id) return MidasDB.names[id] end
local printed = {}
ns.Print = function(s) printed[#printed + 1] = s end

-- inbox: header = packageIcon, stationery, sender, subject, money, COD, daysLeft, itemCount
--        invoice = kind, item, buyer, bid, buyout, deposit, consignment, moneyDelay, etaHour, etaMin, count
local inbox = {}
local function saleMail(item, count, buyout, cut, deposit, daysLeft)
  return { header = { "i", "s", "Stormwind Auction House", "Auction successful: " .. item, buyout - cut + deposit, 0, daysLeft, 0 },
           invoice = { "seller", item, "Buyer", buyout, buyout, deposit, cut, 0, 0, 0, count } }
end
_G.GetInboxNumItems = function() return #inbox end
_G.GetInboxHeaderInfo = function(i) return unpack(inbox[i].header) end
_G.GetInboxInvoiceInfo = function(i) local v = inbox[i].invoice; if v then return unpack(v) end end

assert(loadfile("Midas/Ledger.lua"))("Midas", ns)
local L = ns.Ledger

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end
local function fire(ev, ...) frame.onEvent(frame, ev, ...) end
local function list() return MidasDB.ledger["Player-6933-0ABC"] end

-- buys, posts, cancels
L.Bought(13444, "Major Mana Potion", 20, 300000)
local e = list()[1]
check("a buy: item, amount, total, unit, time, AH", e.k == "buy" and e.id == 13444 and e.q == 20 and e.tot == 300000
  and e.u == 15000 and e.t == clock and e.ah == "6933|1|Alliance" and not e.unsure)
L.Bought(2589, "Linen Cloth", 1, 99, true)
check("a single-item buy is marked unsure", list()[2].unsure == true)
L.Bought(nil, "x", 1, 1)
check("no item ID: nothing recorded", #list() == 2)
L.Posted(13444, "Major Mana Potion", 5, 16000, 120, 3)
e = list()[3]
check("a post: unit, total, deposit, duration index", e.k == "post" and e.u == 16000 and e.tot == 80000 and e.dep == 120 and e.dur == 3)
L.Cancelled(13444, 5, 15500)
e = list()[4]
check("a cancel, named from the item cache", e.k == "cancel" and e.n == "Major Mana Potion" and e.q == 5 and e.u == 15500)
check("each entry is logged", #MidasDB.ledgerLog == 4 and MidasDB.ledgerLog[1]:find("buy Major Mana Potion x20") ~= nil)

-- sales from the mailbox
MidasDB.ledger = nil
inbox = { saleMail("Major Mana Potion", 5, 80000, 4000, 120, 29.5),          -- sent 12 h ago
          { header = { "i", "s", "Bob", "hi", 100, 0, 3, 0 } },               -- not an AH mail
          saleMail("Major Mana Potion", 5, 80000, 4000, 120, 29.0) }          -- same sale amount, sent a day ago
fire("MAIL_INBOX_UPDATE")
check("nothing is read with the mailbox closed", MidasDB.ledger == nil or #list() == 0)
fire("MAIL_SHOW"); fire("MAIL_INBOX_UPDATE")
check("both sales are recorded, even with the same amount and price", #list() == 2)
e = list()[1]
check("a sale: item ID from the name, count, gross, AH cut, deposit back, what the mail pays",
  e.k == "sale" and e.id == 13444 and e.q == 5 and e.tot == 80000 and e.cut == 4000 and e.dep == 120 and e.net == 76120)
check("the sale time is when the mail was sent (30 days minus days left)", e.t == clock - 43200 and list()[2].t == clock - 86400)
check("the player is told", printed[1] == "ledger: 2 new sales from the mailbox")

clock = clock + 600
inbox[1].header[7] = 29.5 - 600 / 86400; inbox[3].header[7] = 29.0 - 600 / 86400   -- 10 minutes later
fire("MAIL_INBOX_UPDATE")
check("reading the same mails again adds nothing", #list() == 2)
table.remove(inbox, 1)   -- one taken
inbox[#inbox + 1] = saleMail("Major Mana Potion", 5, 80000, 4000, 120, 30)    -- a new identical sale, just now
fire("MAIL_INBOX_UPDATE")
check("a new sale identical to an earlier one is still recorded", #list() == 3 and list()[3].t == clock)
inbox[#inbox + 1] = saleMail("Unheard Of Thing", 1, 500, 25, 0, 30)
fire("MAIL_INBOX_UPDATE")
check("an item Midas doesn't know is kept by name", list()[4].n == "Unheard Of Thing" and list()[4].id == nil)

-- this client's invoices: bid = the amount, buyout = 1 (a flag), seen on a buyer invoice
inbox[#inbox + 1] = saleMail("Flagged Buyout", 3, 900, 45, 10, 30)
inbox[#inbox].invoice[5] = 1
fire("MAIL_INBOX_UPDATE")
check("a buyout of 1 is a flag: the bid is the sale amount", list()[5].n == "Flagged Buyout" and list()[5].tot == 900)
-- a buyer invoice ("Auction won") is not a sale
inbox[#inbox + 1] = { header = { "i", "s", "Alliance Auction House", "Auction won: Charred Wolf Meat", 0, 0, 30, 1 },
                      invoice = { "buyer", "Charred Wolf Meat", "Seller", 5, 1, 0, 0, 0, 0, 0, 1, false } }
fire("MAIL_INBOX_UPDATE")
check("an Auction won mail is not recorded as a sale", #list() == 5)

-- the probe
check("the probe records raw header and invoice values", MidasDB.probe.invoice and MidasDB.probe.invoice.invoiceApi == true
  and MidasDB.probe.invoice.mails[1].subject ~= nil and MidasDB.probe.invoice.mails[1].invoice[1] ~= nil)

-- a client without invoices: nothing breaks
_G.GetInboxInvoiceInfo = nil
check("no invoice API: no sales, no error", L.ReadMail() == 0)
local _, err = pcall(fire, "MAIL_INBOX_UPDATE")
check("events survive it", err == nil)
fire("MAIL_CLOSED")

-- the cap
MidasDB.ledger = nil
L.KEEP = 3
for i = 1, 5 do L.Bought(i, "x", 1, i) end
check("the oldest entries are dropped past the cap", #list() == 3 and list()[1].id == 3)

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
