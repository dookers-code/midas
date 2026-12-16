local ADDON, ns = ...
ns.name = ADDON

MidasDB = MidasDB or {}

function ns.Print(...)
  print("|cffffd100Midas:|r", ...)
end

SLASH_MIDAS1 = "/midas"
SlashCmdList.MIDAS = function(msg)
  msg = msg or ""
  local cmd = msg:match("^(%S*)") or ""
  if cmd == "" or cmd == "ui" then
    ns.UI.Toggle()
  elseif cmd == "debug" then
    ns.SetS("chatDebug", not ns.S("chatDebug"))
    ns.Print("chat debug output " .. (ns.S("chatDebug") and "on" or "off"))
  elseif cmd == "help" then
    ns.Print("/midas (window) | scan | quick | price <item> | ah | chars | craft | queue | debug | probe | ahframe")
  elseif cmd == "craft" then
    for _, line in ipairs(ns.Crafts.Lines()) do ns.Print(line) end
  elseif cmd == "queue" then
    if ns.QueueWindow then ns.QueueWindow.Toggle() end
  elseif cmd == "chars" then
    ns.Chars.Snapshot("self", nil, "command")   -- so the current character is up to date in the list
    for _, line in ipairs(ns.Chars.Lines()) do ns.Print(line) end
  elseif cmd == "probe" then
    ns.RunProbe()
  elseif cmd == "scan" then
    ns.StartScan()
  elseif cmd == "price" then
    local id = tonumber(msg:match("item:(%d+)")) or tonumber(msg:match("^%S+%s+(%d+)"))
    if not id then return ns.Print("usage: /midas price <itemID or item link>") end
    local rows = ns.LookupItem(id)
    if #rows == 0 then return ns.Print("no data for item " .. id) end
    for _, r in ipairs(rows) do
      ns.Print(("%s: MV %s, min %s, qty %s, %s, %d samples"):format(r.label, ns.Money(r.mv), ns.Money(r.rec.m),
        tostring(r.rec.q), ns.Ago(r.rec.t), #r.rec.h))
    end
  elseif cmd == "ah" then
    for key, db in pairs(MidasDB.prices or {}) do
      local n, newest = 0, 0
      for _, rec in pairs(db) do n = n + 1; if rec.t > newest then newest = rec.t end end
      ns.Print(("%s: %d items, last scan %s"):format(key, n, ns.Ago(newest)))
    end
  elseif cmd == "ahframe" then
    ns.ProbeAHFrame()
  elseif cmd == "quick" then
    ns.StartQuickScan()
  else
    ns.Print("unknown command; try /midas help")
  end
end
