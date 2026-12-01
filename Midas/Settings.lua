local _, ns = ...

-- Defaults live here; MidasDB.settings only stores what the user changed.
ns.defaults = {
  undercut = 1,      -- copper to undercut by when posting (0 = match the lowest price)
  staleHours = 48,   -- scan data older than this is shown dimmed
  tooltip = true,    -- show Midas lines in item tooltips
  liveMode = "fast", -- group live search: "fast" (price + quantity) or "full" (every listing)
  chatDebug = false, -- print scan progress/debug lines to chat (/midas debug)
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
