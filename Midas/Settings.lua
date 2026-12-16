local _, ns = ...

-- Defaults live here; MidasDB.settings only stores what the user changed.
ns.defaults = {
  undercut = 1,      -- copper to undercut by when posting (0 = match the lowest price)
  staleHours = 48,   -- scan data older than this is shown dimmed
  moneyIcons = true,  -- show gold/silver/copper as coin icons (off = g s c letters)
  tooltip = true,    -- show Midas lines in item tooltips
  enableBuying = true,  -- allow buying from the Shopping tab (two clicks: Buy, then Confirm)
  postLowPct = 30,   -- warn when a posting price is this many % below market value (0 = off)
  postDuration = 3,  -- remembered posting duration (1 = shortest)
  priceGuard = 10,   -- % a purchase quote may exceed the listings you saw before Confirm needs Shift (0 = off)
  chatDebug = false, -- print scan progress/debug lines to chat (/midas debug)
  snipePct = 50,     -- after a scan, list items whose lowest is at least this many % under market value (0 = off)
}

function ns.S(key)
  local s = MidasDB.settings
  if s and s[key] ~= nil then return s[key] end
  return ns.defaults[key]
end

function ns.SetS(key, value)
  MidasDB.settings = MidasDB.settings or {}
  MidasDB.settings[key] = value
end
