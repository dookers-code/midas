-- Run with: lua5.1 tests/test_reposts.lua   (from the repo root)
local ns = {}
_G.MidasDB = {}
local clock = 1700000000
_G.time = function() return clock end
_G.UnitGUID = function(u) return u == "player" and "Player-6933-0ABC" or nil end

assert(loadfile("Midas/Reposts.lua"))("Midas", ns)
local R = ns.Reposts

local passed, failed = 0, 0
local function check(name, cond) if cond then passed = passed + 1 else failed = failed + 1; print("FAIL: " .. name) end end

-- adding
R.Add({ id = 10, qty = 20, price = 8000 })
check("an entry is stored per character", MidasDB.reposts["Player-6933-0ABC"][1].id == 10)
R.Add({ id = 10, qty = 5, price = 7900 })
local e = R.Find(10)
check("a second cancel of the same item adds up, newer price wins", e.qty == 25 and e.price == 7900 and #R.List() == 1)
R.Add({ id = 11, qty = 0 })
R.Add({ qty = 3 })
check("empty or itemless entries are ignored", #R.List() == 1)
R.Add({ id = 11, qty = 3 })
check("no advice price is fine (the Post tab suggests one)", R.Find(11) and R.Find(11).price == nil)

-- status: in the bags first
local bags = { [11] = 3 }
local st = R.Status(function(id) return bags[id] end)
check("entries in the bags come first, with how many are there", st[1].id == 11 and st[1].have == 3 and st[2].id == 10 and st[2].have == 0)

-- posting
R.Posted(10, 20)
check("posting part of it leaves the rest", R.Find(10).qty == 5)
R.Posted(10, 5)
check("posting the rest removes it", R.Find(10) == nil)
R.Posted(99, 1)
check("posting something not listed changes nothing", #R.List() == 1)
R.Remove(11)
check("Remove drops an entry", #R.List() == 0)

-- pruning
R.Add({ id = 12, qty = 1 })
clock = clock + R.KEEP + 1
R.Add({ id = 13, qty = 1 })
R.Prune()
check("entries older than a week are forgotten", R.Find(12) == nil and R.Find(13) ~= nil)

-- confirming cancels
R.Clicked(501, { id = 20, qty = 4, price = 100 })
check("a click alone lists nothing", R.Find(20) == nil)
check("confirming an unknown auction does nothing", R.Confirm(999) == false)
check("AUCTION_CANCELED for that auction confirms it", R.Confirm(501) == true and R.Find(20).qty == 4)
check("a confirmed cancel is no longer pending", R.pending[501] == nil and R.Confirm(501) == false)

R.Clicked(502, { id = 21, qty = 2 })
R.Reconcile({ [502] = true })
check("still among your auctions: still pending", R.pending[502] ~= nil and R.Find(21) == nil)
R.Reconcile({})
check("gone from your auctions: confirmed", R.pending[502] == nil and R.Find(21) ~= nil)

R.Clicked(503, { id = 22, qty = 1 })
clock = clock + R.PENDING_WAIT + 1
R.Reconcile({ [503] = true })
check("still listed a minute later: the cancel failed, forget it", R.pending[503] == nil and R.Find(22) == nil)

-- no GUID: nothing breaks
_G.UnitGUID = function() return nil end
check("no GUID: an empty list", #R.List() == 0)
R.Add({ id = 30, qty = 1 })

print(("%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
