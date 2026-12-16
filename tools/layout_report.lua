-- Run with: lua5.1 tools/layout_report.lua [tab]   (from the repo root)
-- Builds every tab in the stand-in API of tests/ui_smoke.lua, works out where each text, button and edit box
-- lands from its anchors, and lists the ones that overlap each other or spill out of the window.
--
-- It estimates: text width comes from character counts (the client's fonts differ a little), and anything
-- anchored in a way it can't follow is skipped. A clean report is a hint, not proof; check the game.
local only = arg and arg[1]

-- the smoke test leaves its namespace and frames in _G.__smoke; quiet its own output
local realWrite, realPrint = io.write, print
io.write = function() end
dofile("tests/ui_smoke.lua")
io.write, print = realWrite, realPrint
local S = assert(_G.__smoke, "tests/ui_smoke.lua did not export __smoke")
local UI = S.ns.UI

local PANEL_W, PANEL_H = 760, 462   -- the content area: 780 x 540 window, less borders, title and tabs

local FONT = {   -- per-character width and line height, rough (Arial Narrow, UI.lua's font objects)
  MidasFont = { 5.8, 16 }, MidasFontAccent = { 5.8, 16 }, MidasFontMuted = { 5.8, 16 },
  MidasFontSmall = { 5, 14 }, MidasFontAccentSmall = { 5, 14 }, MidasFontMutedSmall = { 5, 14 },
  MidasFontLarge = { 7.5, 20 }, MidasFontLargeText = { 7.5, 20 },
}
local function plain(s) return (tostring(s or ""):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""):gsub("|T.-|t", "WW")) end

local rects = {}
local function anchorOf(r, point)
  local x = point:find("LEFT") and r.l or point:find("RIGHT") and r.r or (r.l + r.r) / 2
  local y = point:find("TOP") and r.t or point:find("BOTTOM") and r.b or (r.t + r.b) / 2
  return x, y
end

local rectOf
local function natural(o)
  local w, h = rawget(o, "_w"), rawget(o, "_h")
  if rawget(o, "_kind") == "font" then
    local f = FONT[rawget(o, "_template") or ""] or { 6.2, 12 }
    local text = plain(rawget(o, "_text"))
    local tw = #text * f[1]
    if w and w > 0 then
      if rawget(o, "_wrap") ~= false and tw > w then h = h or f[2] * math.ceil(tw / w) end
    else
      w = tw
    end
    h = h or f[2]
  end
  return w, h
end

function rectOf(o, depth)
  depth = depth or 0
  if rects[o] ~= nil then return rects[o] or nil end
  if depth > 40 then return nil end
  rects[o] = false   -- guards loops
  local parent = rawget(o, "_parent")
  local all = rawget(o, "_all")
  local r
  if all then
    local base = (all == true) and parent or all
    local br = base and rectOf(base, depth + 1)
    if br then r = { l = br.l, r = br.r, t = br.t, b = br.b } end
  else
    local pts = rawget(o, "_points") or {}
    if #pts > 0 then
      local w, h = natural(o)
      local xs, ys = {}, {}
      local ok = true
      for _, p in ipairs(pts) do
        local rel = p.rel or parent
        local rr = rel and rectOf(rel, depth + 1)
        if not rr then ok = false; break end
        local ax, ay = anchorOf(rr, p.relPoint or p.point)
        ax, ay = ax + (p.x or 0), ay - (p.y or 0)   -- WoW's y grows upward; these rects grow downward
        local pt = p.point
        local hx = pt:find("LEFT") and "l" or pt:find("RIGHT") and "r" or "c"
        local vy = pt:find("TOP") and "t" or pt:find("BOTTOM") and "b" or "c"
        xs[hx], ys[vy] = ax, ay
      end
      if ok then
        local l, rr_, t, b
        if xs.l and xs.r then l, rr_ = xs.l, xs.r
        elseif w then
          if xs.l then l, rr_ = xs.l, xs.l + w elseif xs.r then l, rr_ = xs.r - w, xs.r elseif xs.c then l, rr_ = xs.c - w / 2, xs.c + w / 2 end
        end
        if ys.t and ys.b then t, b = ys.t, ys.b
        elseif h then
          if ys.t then t, b = ys.t, ys.t + h elseif ys.b then t, b = ys.b - h, ys.b elseif ys.c then t, b = ys.c - h / 2, ys.c + h / 2 end
        end
        if l and t then r = { l = l, r = rr_, t = t, b = b } end
      end
    end
  end
  rects[o] = r or false
  return r
end

local function shown(o, root)
  local cur = o
  while cur and cur ~= root do
    if rawget(cur, "_shown") == false then return false end
    cur = rawget(cur, "_parent")
  end
  return cur == root
end

local function isAncestor(a, b)   -- a is an ancestor of b
  local cur = rawget(b, "_parent")
  while cur do if cur == a then return true end cur = rawget(cur, "_parent") end
  return false
end

local function describe(o)
  local kind = rawget(o, "_kind") or "?"
  local text = plain(rawget(o, "_text"))
  if #text > 40 then text = text:sub(1, 37) .. "..." end
  if kind == "font" then return ("text %q"):format(text) end
  if text ~= "" then return ("%s %q"):format(kind, text) end
  return kind
end

-- every object that can hold a point: the smoke test's frames plus the font strings and textures they made
local objects, seen = {}, {}
local function add(o) if o and not seen[o] then seen[o] = true; objects[#objects + 1] = o end end
for _, f in ipairs(S.frames) do add(f) end
for _, f in ipairs(S.fonts or {}) do add(f) end

local total = 0
for _, key in ipairs(UI.order) do
  local p = UI.panels[key]
  if p.frame and (not only or only == key) then
    rects = {}
    rects[p.frame] = { l = 0, r = PANEL_W, t = 0, b = PANEL_H }
    local widgets = {}
    for _, o in ipairs(objects) do
      local kind = rawget(o, "_kind")
      local leaf = kind == "font" or kind == "Button" or kind == "EditBox" or kind == "CheckButton"
      if leaf and o ~= p.frame and shown(o, p.frame) and plain(rawget(o, "_text")) ~= "" or (leaf and kind ~= "font" and shown(o, p.frame)) then
        local r = rectOf(o)
        if r and r.r and r.b then widgets[#widgets + 1] = { o = o, r = r } end
      end
    end
    local lines = {}
    for i = 1, #widgets do
      local a = widgets[i]
      if a.r.l < -1 or a.r.r > PANEL_W + 1 or a.r.t < -1 or a.r.b > PANEL_H + 1 then
        lines[#lines + 1] = ("  outside the window: %s at x %d-%d, y %d-%d"):format(describe(a.o), a.r.l, a.r.r, a.r.t, a.r.b)
      end
      for j = i + 1, #widgets do
        local b = widgets[j]
        local ox = math.min(a.r.r, b.r.r) - math.max(a.r.l, b.r.l)
        local oy = math.min(a.r.b, b.r.b) - math.max(a.r.t, b.r.t)
        if ox > 2 and oy > 2 and not isAncestor(a.o, b.o) and not isAncestor(b.o, a.o) then
          lines[#lines + 1] = ("  overlap %dx%d px: %s (x %d, y %d) and %s (x %d, y %d)"):format(ox, oy,
            describe(a.o), a.r.l, a.r.t, describe(b.o), b.r.l, b.r.t)
        end
      end
    end
    table.sort(lines)
    print(("%s: %d widgets placed, %d problem(s)"):format(key, #widgets, #lines))
    for _, l in ipairs(lines) do print(l) end
    total = total + #lines
  end
end
print(("%d problem(s) in all"):format(total))
