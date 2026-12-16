local _, ns = ...

-- Minimal UI toolkit + main window. Panels are plain frames parented to the window's content
-- area, so they can later be re-parented into a tab on the auction house frame.
local UI = { panels = {}, order = {}, current = nil }
ns.UI = UI

local BACKDROP = {
  bgFile = "Interface\\Buttons\\WHITE8x8",
  edgeFile = "Interface\\Buttons\\WHITE8x8",
  edgeSize = 1,
}
local BACKDROP_TEMPLATE = BackdropTemplateMixin and "BackdropTemplate" or nil

-- The desktop app's dark palette (tools/portal.html :root), so the addon and the app look like one product.
UI.C = {
  bg = { 0.071, 0.071, 0.067 },       -- #121211
  surface = { 0.102, 0.102, 0.098 },  -- #1a1a19
  surface2 = { 0.137, 0.137, 0.129 }, -- #232321
  line = { 0.2, 0.2, 0.184 },         -- #33332f
  text = { 0.941, 0.937, 0.925 },     -- #f0efec
  text2 = { 0.765, 0.761, 0.718 },    -- #c3c2b7
  muted = { 0.553, 0.549, 0.518 },    -- #8d8c84
  accent = { 0.878, 0.706, 0.29 },    -- #e0b44a
}
local C = UI.C
UI.SELECTED = { C.accent[1], C.accent[2], C.accent[3], 0.18 }   -- a selected list row

-- Fonts: Arial Narrow (ships with every client) instead of the game's Friz Quadrata. UI.Text takes the
-- game's template names and swaps in these, so panels keep saying "GameFontNormal" for a heading colour.
UI.FONT_FILE = "Fonts\\ARIALN.TTF"
local FONTS = {   -- name, size, colour, the game template it replaces
  { "MidasFont", 14, "text", "GameFontHighlight" },
  { "MidasFontAccent", 14, "accent", "GameFontNormal" },
  { "MidasFontSmall", 12, "text2", "GameFontHighlightSmall" },
  { "MidasFontAccentSmall", 12, "accent", "GameFontNormalSmall" },
  { "MidasFontMuted", 14, "muted", "GameFontDisable" },
  { "MidasFontMutedSmall", 12, "muted", "GameFontDisableSmall" },
  { "MidasFontLarge", 18, "accent", "GameFontNormalLarge" },
  { "MidasFontLargeText", 18, "text", "GameFontHighlightLarge" },
}
UI.FONT_FOR = {}
for _, f in ipairs(FONTS) do
  local name, size, colour, replaces = f[1], f[2], f[3], f[4]
  if CreateFont then
    local font = CreateFont(name)
    font:SetFont(UI.FONT_FILE, size, "")
    font:SetTextColor(C[colour][1], C[colour][2], C[colour][3])
    font:SetShadowOffset(1, -1)
    font:SetShadowColor(0, 0, 0, 0.6)
  end
  UI.FONT_FOR[replaces] = name
end
function UI.Font(template) return UI.FONT_FOR[template or "GameFontHighlight"] or template end

-- A flat box. r may name a palette colour instead ("surface"; then g is the alpha).
function UI.Box(parent, name, r, g, b, a)
  if type(r) == "string" then
    local c = C[r]
    r, g, b, a = c[1], c[2], c[3], g or 1
  end
  local f = CreateFrame("Frame", name, parent, BACKDROP_TEMPLATE)
  if f.SetBackdrop then
    f:SetBackdrop(BACKDROP)
    f:SetBackdropColor(r or C.surface[1], g or C.surface[2], b or C.surface[3], a or 0.95)
    f:SetBackdropBorderColor(C.line[1], C.line[2], C.line[3], 1)
  else
    local bg = f:CreateTexture(nil, "BACKGROUND")
    bg:SetAllPoints()
    bg:SetColorTexture(r or C.surface[1], g or C.surface[2], b or C.surface[3], a or 0.95)
  end
  return f
end

function UI.Text(parent, text, template)
  local fs = parent:CreateFontString(nil, "OVERLAY", UI.Font(template))
  fs:SetText(text or "")
  fs:SetJustifyH("LEFT")
  return fs
end

local function setBorder(f, c, a)
  if f.SetBackdropBorderColor then f:SetBackdropBorderColor(c[1], c[2], c[3], a or 1) end
end

-- Flat button: dark fill, thin border, a faint gold wash on hover. UI.Primary() marks a tab's main action.
function UI.Button(parent, text, w, h, onClick)
  local b = CreateFrame("Button", nil, parent, BACKDROP_TEMPLATE)
  b:SetSize(w or 100, h or 22)
  if b.SetBackdrop then
    b:SetBackdrop(BACKDROP)
    b:SetBackdropColor(C.surface2[1], C.surface2[2], C.surface2[3], 1)
    setBorder(b, C.line)
  end
  local fs = b:CreateFontString(nil, "OVERLAY")
  fs:SetPoint("LEFT", 4, 0)
  fs:SetPoint("RIGHT", -4, 0)
  b:SetFontString(fs)
  b:SetNormalFontObject("MidasFont")
  b:SetHighlightFontObject("MidasFont")
  b:SetDisabledFontObject("MidasFontMuted")
  b:SetPushedTextOffset(0, -1)
  local hl = b:CreateTexture(nil, "HIGHLIGHT")
  hl:SetPoint("TOPLEFT", 1, -1)
  hl:SetPoint("BOTTOMRIGHT", -1, 1)
  hl:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 0.14)
  b:SetText(text or "")
  if onClick then b:SetScript("OnClick", onClick) end
  return b
end

-- The main action of a tab (Full scan, Buy, Post): gold text and border, dimmed while disabled.
function UI.Primary(b)
  b:SetNormalFontObject("MidasFontAccent")
  b:SetHighlightFontObject("MidasFontAccent")
  local function state() setBorder(b, b:IsEnabled() and C.accent or C.line) end
  b:HookScript("OnEnable", state)
  b:HookScript("OnDisable", state)
  state()
  return b
end

-- One of a set of choices (the Post tab's durations): gold text and border when chosen, still clickable.
function UI.Choose(b, on)
  b:SetNormalFontObject(on and "MidasFontAccent" or "MidasFont")
  setBorder(b, on and C.accent or C.line)
end

function UI.EditBox(parent, w, h)
  local e = CreateFrame("EditBox", nil, parent, BACKDROP_TEMPLATE)
  e:SetSize(w or 120, h or 20)
  if e.SetBackdrop then
    e:SetBackdrop(BACKDROP)
    e:SetBackdropColor(C.bg[1], C.bg[2], C.bg[3], 1)
    setBorder(e, C.line)
  end
  e:SetFontObject("MidasFont")
  e:SetTextInsets(6, 6, 0, 0)
  e:SetAutoFocus(false)
  e:SetScript("OnEscapePressed", function(self) self:ClearFocus() end)
  e:SetScript("OnEnterPressed", function(self) self:ClearFocus() end)
  e:HookScript("OnEditFocusGained", function(self) setBorder(self, C.accent) end)
  e:HookScript("OnEditFocusLost", function(self) setBorder(self, C.line) end)
  return e
end

-- Flat checkbox (16 px square; a gold square inside when ticked). Put its label to the right of it.
function UI.Check(parent)
  local c = CreateFrame("CheckButton", nil, parent, BACKDROP_TEMPLATE)
  c:SetSize(16, 16)
  if c.SetBackdrop then
    c:SetBackdrop(BACKDROP)
    c:SetBackdropColor(C.bg[1], C.bg[2], C.bg[3], 1)
    setBorder(c, C.line)
  end
  local tick = c:CreateTexture(nil, "ARTWORK")
  tick:SetPoint("TOPLEFT", 3, -3)
  tick:SetPoint("BOTTOMRIGHT", -3, 3)
  tick:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 1)
  c:SetCheckedTexture(tick)
  local hl = c:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints()
  hl:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 0.2)
  return c
end

-- A vertical gradient, bottom colour to top colour ({ r, g, b, a } each). Newer clients take colour objects,
-- older ones numbers (SetGradientAlpha); a flat colour if neither works.
function UI.Gradient(tex, bottom, top)
  tex:SetColorTexture(1, 1, 1, 1)
  if CreateColor and pcall(tex.SetGradient, tex, "VERTICAL", CreateColor(unpack(bottom)), CreateColor(unpack(top))) then return end
  if tex.SetGradientAlpha and pcall(tex.SetGradientAlpha, tex, "VERTICAL",
      bottom[1], bottom[2], bottom[3], bottom[4], top[1], top[2], top[3], top[4]) then return end
  tex:SetColorTexture(bottom[1], bottom[2], bottom[3], (bottom[4] + top[4]) / 2)
end

-- A window tab: plain text, a gold underline when selected.
function UI.Tab(parent, text, onClick)
  local t = CreateFrame("Button", nil, parent)
  t:SetHeight(26)
  local fs = t:CreateFontString(nil, "OVERLAY")
  fs:SetPoint("CENTER", 0, 1)
  t:SetFontString(fs)
  t:SetNormalFontObject("MidasFontMuted")
  t:SetHighlightFontObject("MidasFont")
  t:SetText(text)
  local line = t:CreateTexture(nil, "ARTWORK")
  line:SetPoint("BOTTOMLEFT", 6, 0)
  line:SetPoint("BOTTOMRIGHT", -6, 0)
  line:SetHeight(2)
  line:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 1)
  line:Hide()
  function t:SetSelected(on)
    line:SetShown(on)
    self:SetNormalFontObject(on and "MidasFont" or "MidasFontMuted")
  end
  t:SetScript("OnClick", onClick)
  return t
end

-- Scrolling list without Blizzard scroll templates: a fixed set of row buttons plus a data offset.
-- opts: rowHeight, rows, build(row) creates the row's widgets, update(row, data, index) fills them.
function UI.List(parent, opts)
  local list = { data = {}, offset = 0, rows = {}, opts = opts }
  local rowH = opts.rowHeight or 20
  for i = 1, opts.rows do
    local row = CreateFrame("Button", nil, parent)
    row:SetHeight(rowH)
    row:SetPoint("TOPLEFT", parent, "TOPLEFT", 0, -(i - 1) * rowH)
    row:SetPoint("TOPRIGHT", parent, "TOPRIGHT", -14, -(i - 1) * rowH)
    local hl = row:CreateTexture(nil, "HIGHLIGHT")
    hl:SetAllPoints()
    hl:SetColorTexture(1, 1, 1, 0.08)
    if i % 2 == 0 then
      local stripe = row:CreateTexture(nil, "BACKGROUND")
      stripe:SetAllPoints()
      stripe:SetColorTexture(1, 1, 1, 0.03)
    end
    opts.build(row)
    list.rows[i] = row
  end

  -- thin scrollbar track + thumb (display and click-to-jump only; the wheel does the scrolling)
  local track = parent:CreateTexture(nil, "ARTWORK")
  track:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, 0)
  track:SetPoint("BOTTOMRIGHT", parent, "BOTTOMRIGHT", 0, 0)
  track:SetWidth(8)
  track:SetColorTexture(1, 1, 1, 0.04)
  local thumb = parent:CreateTexture(nil, "OVERLAY")
  thumb:SetWidth(8)
  thumb:SetColorTexture(C.accent[1], C.accent[2], C.accent[3], 0.55)
  list.thumb, list.track = thumb, track

  local function visible()
    local h = parent:GetHeight()
    if h and h > 0 then return math.min(opts.rows, math.max(1, math.floor(h / rowH))) end
    return opts.rows
  end
  local function maxOffset() return math.max(0, #list.data - visible()) end

  function list:Refresh()
    local n = #self.data
    if self.offset > maxOffset() then self.offset = maxOffset() end
    if self.offset < 0 then self.offset = 0 end
    local vis = visible()
    for i, row in ipairs(self.rows) do
      local d = (i <= vis) and self.data[self.offset + i] or nil
      if d then
        row:Show()
        opts.update(row, d, self.offset + i)
      else
        row:Hide()
      end
    end
    local h = parent:GetHeight() or 0
    if n > vis and h > 0 then
      local th = math.max(20, h * vis / n)
      local travel = h - th
      thumb:SetHeight(th)
      thumb:ClearAllPoints()
      thumb:SetPoint("TOPRIGHT", parent, "TOPRIGHT", 0, -travel * (self.offset / maxOffset()))
      thumb:Show()
    else
      thumb:Hide()
    end
  end

  function list:SetData(data, keepOffset)
    self.data = data or {}
    if not keepOffset then self.offset = 0 end
    self:Refresh()
  end

  parent:SetScript("OnSizeChanged", function() list:Refresh() end)
  parent:EnableMouseWheel(true)
  parent:SetScript("OnMouseWheel", function(_, delta)
    local step = IsShiftKeyDown() and visible() or 3
    list.offset = list.offset - delta * step
    list:Refresh()
  end)
  return list
end

-- Popup menu: a scrollable list of { text, value } entries under an anchor frame. Clicking an entry
-- calls onPick(value); clicking anywhere else closes it. (No dependency on Blizzard dropdown templates.)
function UI.Menu(anchor, entries, onPick)
  local m = UI._menu
  if not m then
    m = UI.Box(UIParent, nil, "surface2", 0.98)
    m:SetFrameStrata("FULLSCREEN_DIALOG")
    m:SetClampedToScreen(true)
    m:Hide()
    local catcher = CreateFrame("Button", nil, UIParent)
    catcher:SetAllPoints(UIParent)
    catcher:SetFrameStrata("FULLSCREEN")
    catcher:Hide()
    catcher:SetScript("OnClick", function() m:Hide() end)
    m:SetScript("OnShow", function() catcher:Show() end)
    m:SetScript("OnHide", function() catcher:Hide() end)
    local area = CreateFrame("Frame", nil, m)
    area:SetPoint("TOPLEFT", 2, -2)
    area:SetPoint("BOTTOMRIGHT", -2, 2)
    m.list = UI.List(area, {
      rowHeight = 20, rows = 18,
      build = function(row)
        row.text = UI.Text(row, "", "GameFontHighlight")
        row.text:SetPoint("LEFT", 6, 0)
        row:SetScript("OnClick", function(self)
          local pick = m.onPick
          m:Hide()
          if pick then pick(self.value) end
        end)
      end,
      update = function(row, d) row.value = d.value; row.text:SetText(d.text) end,
    })
    UI._menu = m
  end
  m.onPick = onPick
  m:SetSize(250, math.min(#entries, 18) * 20 + 4)
  m:ClearAllPoints()
  m:SetPoint("TOPLEFT", anchor, "BOTTOMLEFT", 0, -2)
  m.list:SetData(entries)
  m:Show()
end

function UI.HideMenu() if UI._menu then UI._menu:Hide() end end

-- Modal text prompt. opts: title, hint, multiline, text, accept (button label). onAccept(text) is called on OK.
function UI.Prompt(opts, onAccept)
  local p = UI._prompt
  if not p then
    p = UI.Box(UIParent, "MidasPrompt", "surface", 0.99)
    p:SetFrameStrata("FULLSCREEN_DIALOG")
    p:SetSize(480, 230)
    p:SetPoint("CENTER", UIParent, "CENTER", 0, 80)
    p:EnableMouse(true)
    p.title = UI.Text(p, "", "GameFontNormalLarge")
    p.title:SetPoint("TOPLEFT", 14, -12)
    p.hint = UI.Text(p, "", "GameFontHighlightSmall")
    p.hint:SetPoint("TOPLEFT", 14, -38)
    p.hint:SetWidth(452)
    p.hint:SetTextColor(0.7, 0.7, 0.7)
    local boxBg = UI.Box(p, nil, "bg")
    boxBg:SetPoint("TOPLEFT", 14, -72)
    boxBg:SetPoint("BOTTOMRIGHT", -14, 46)
    p.boxBg = boxBg
    p.edit = CreateFrame("EditBox", nil, boxBg)
    p.edit:SetPoint("TOPLEFT", 6, -6)
    p.edit:SetPoint("BOTTOMRIGHT", -6, 6)
    p.edit:SetFontObject("MidasFont")
    p.edit:SetAutoFocus(false)
    p.edit:SetScript("OnEscapePressed", function() p:Hide() end)
    p.ok = UI.Button(p, "OK", 90, 24, function()
      local text, cb = p.edit:GetText() or "", p.onAccept
      p:Hide()
      if cb then cb(text) end
    end)
    p.ok:SetPoint("BOTTOMRIGHT", -112, 12)
    p.cancel = UI.Button(p, "Cancel", 90, 24, function() p:Hide() end)
    p.cancel:SetPoint("BOTTOMRIGHT", -14, 12)
    p.edit:SetScript("OnEnterPressed", function(self)
      if not p.multiline then p.ok:Click() end   -- plain Enter accepts single-line prompts
    end)
    p:Hide()
    UI._prompt = p
  end
  p.onAccept = onAccept
  p.multiline = opts.multiline and true or false
  p.title:SetText(opts.title or "")
  p.hint:SetText(opts.hint or "")
  p.ok:SetText(opts.accept or "OK")
  p.edit:SetMultiLine(p.multiline)
  p.edit:SetMaxLetters(p.multiline and 20000 or 200)
  p.edit:SetText(opts.text or "")
  p:SetHeight(p.multiline and 260 or 150)
  p:Show()
  p.edit:SetFocus()
end

-- Modal confirmation with a list of warning lines. onAccept() runs FIRST in the accept click and the dialog
-- hides afterwards: a protected call made from onAccept must be the first thing the click does.
function UI.Confirm(opts, onAccept)
  local c = UI._confirm
  if not c then
    c = UI.Box(UIParent, "MidasConfirm", "surface", 0.99)
    c:SetFrameStrata("FULLSCREEN_DIALOG")
    c:SetWidth(500)
    c:SetPoint("CENTER", UIParent, "CENTER", 0, 80)
    c:EnableMouse(true)
    c.title = UI.Text(c, "", "GameFontNormalLarge")
    c.title:SetPoint("TOPLEFT", 16, -14)
    c.body = UI.Text(c, "", "GameFontHighlight")
    c.body:SetPoint("TOPLEFT", 16, -46)
    c.body:SetWidth(468)
    c.body:SetSpacing(6)
    c.ok = UI.Button(c, "OK", 150, 26, function()
      local cb = c.onAccept
      if cb then cb() end   -- before anything else: this may be a protected call
      c:Hide()
    end)
    c.ok:SetPoint("BOTTOMRIGHT", -176, 14)
    c.cancel = UI.Button(c, "Cancel", 150, 26, function() c:Hide() end)
    c.cancel:SetPoint("BOTTOMRIGHT", -16, 14)
    tinsert(UISpecialFrames, "MidasConfirm")
    c:Hide()
    UI._confirm = c
  end
  c.onAccept = onAccept
  c.title:SetText(opts.title or "Are you sure?")
  local lines = {}
  for i, l in ipairs(opts.lines or {}) do lines[i] = "|cffff9900-|r " .. l end
  c.body:SetText(table.concat(lines, "\n"))
  c.ok:SetText(opts.accept or "Continue")
  c.cancel:SetText(opts.cancel or "Cancel")
  c:SetHeight(110 + 20 * math.max(1, #lines) + 18 * (#lines > 2 and 1 or 0))
  c:Show()
end

---------------------------------------------------------------------------
-- Main window
---------------------------------------------------------------------------
local WIDTH, HEIGHT = 780, 540
local frame

function UI.RegisterPanel(key, label, build, onShow, tick)
  UI.panels[key] = { key = key, label = label, build = build, onShow = onShow, tick = tick }
  UI.order[#UI.order + 1] = key
end

-- Where each tab lives: "ah" only on the auction house's Midas tab (docked), "window" only in the /midas window.
-- A tab not listed is in both (Craft: browse recipes anywhere, shop for reagents at the AH).
UI.WHERE = { scan = "ah", shopping = "ah", post = "ah", auctions = "ah",
  prices = "window", groups = "window", settings = "window" }
UI.last = {}   -- the last tab used in each place

local function place() return UI.docked and "ah" or "window" end
function UI.InPlace(key, where)
  local w = UI.WHERE[key]
  return w == nil or w == (where or place())
end
function UI.Tabs(where)
  local out = {}
  for _, key in ipairs(UI.order) do
    if UI.InPlace(key, where) then out[#out + 1] = key end
  end
  return out
end
local function defaultTab(where)
  local last = UI.last[where]
  if last and UI.InPlace(last, where) then return last end
  return UI.Tabs(where)[1]
end

function UI.Select(key)
  if key and UI.panels[key] and not UI.InPlace(key) then
    -- the other place's tab: switch places (Craft's "Shop for reagents" or Scan's bargains go to Shopping)
    if UI.WHERE[key] == "ah" then
      local host = _G.AuctionHouseFrame
      if host and host:IsShown() then return UI.Dock(host, key) end
      return ns.Print(("%s is on the auction house's Midas tab: open the auction house first."):format(UI.panels[key].label))
    end
    UI.Undock(false, key)
    return
  end
  if not frame then return end
  for k, p in pairs(UI.panels) do
    if p.frame then p.frame:SetShown(k == key) end
    if p.tab then p.tab:SetSelected(k == key) end
  end
  local p = UI.panels[key]
  if not p then return end
  if not p.frame then
    p.frame = CreateFrame("Frame", nil, frame.content)
    p.frame:SetAllPoints()
    p.build(p.frame)
  end
  p.frame:Show()
  UI.current = key
  UI.last[place()] = key
  if p.onShow then p.onShow(p.frame) end
end

-- Tabs share the window's width: 100 px each while they fit, narrower once there are too many for one row
-- (8 tabs need 812 px; the window is 780 wide, and the auction house frame it docks into isn't wider).
function UI.TabStep(width, count)
  if count < 1 then return 100 end
  return math.min(100, math.floor((width - 24) / count))
end

local function placeTabs(tabY)
  local w = frame:GetWidth()
  if not w or w <= 0 then w = WIDTH end
  local keys = UI.Tabs()
  local step = UI.TabStep(w, #keys)
  local x = 12
  for _, key in ipairs(UI.order) do
    local p = UI.panels[key]
    if p.tab then p.tab:Hide() end
  end
  for _, key in ipairs(keys) do
    local p = UI.panels[key]
    if p.tab then
      p.tab:SetWidth(step - 4)
      p.tab:ClearAllPoints()
      p.tab:SetPoint("TOPLEFT", frame, "TOPLEFT", x, tabY)
      p.tab:Show()
      x = x + step
    end
  end
  frame.tabLine:ClearAllPoints()
  frame.tabLine:SetPoint("TOPLEFT", frame, "TOPLEFT", 10, tabY - 26)
  frame.tabLine:SetPoint("TOPRIGHT", frame, "TOPRIGHT", -10, tabY - 26)
end

local function build()
  frame = UI.Box(UIParent, "MidasFrame", "bg", 0.98)
  frame:SetSize(WIDTH, HEIGHT)
  frame:SetFrameStrata("HIGH")
  frame:SetMovable(true)
  frame:EnableMouse(true)
  frame:SetClampedToScreen(true)
  local pos = MidasDB.settings and MidasDB.settings.pos
  if pos then frame:SetPoint(pos[1], UIParent, pos[1], pos[2], pos[3]) else frame:SetPoint("CENTER") end

  local title = UI.Text(frame, "Midas", "GameFontNormalLarge")
  title:SetPoint("TOPLEFT", 14, -10)
  frame.title = title

  -- drag by the title strip
  local drag = CreateFrame("Frame", nil, frame)
  drag:SetPoint("TOPLEFT"); drag:SetPoint("TOPRIGHT", -30, 0); drag:SetHeight(32)
  drag:EnableMouse(true)
  frame.drag = drag
  drag:RegisterForDrag("LeftButton")
  drag:SetScript("OnDragStart", function() frame:StartMoving() end)
  drag:SetScript("OnDragStop", function()
    frame:StopMovingOrSizing()
    local point, _, _, x, y = frame:GetPoint()
    MidasDB.settings = MidasDB.settings or {}
    MidasDB.settings.pos = { point, x, y }
  end)

  local close = UI.Button(frame, "x", 22, 20, function() frame:Hide() end)
  close:SetPoint("TOPRIGHT", -8, -8)
  frame.close = close

  local content = UI.Box(frame, nil, "surface")
  content:SetPoint("TOPLEFT", 10, -68)
  content:SetPoint("BOTTOMRIGHT", -10, 10)
  frame.content = content

  for _, key in ipairs(UI.order) do
    local p = UI.panels[key]
    p.tab = UI.Tab(frame, p.label, function() UI.Select(key) end)
  end
  frame.tabLine = frame:CreateTexture(nil, "ARTWORK")
  frame.tabLine:SetHeight(1)
  frame.tabLine:SetColorTexture(C.line[1], C.line[2], C.line[3], 1)
  placeTabs(-38)

  -- one-second ticker for panels that show ages / countdowns
  local acc = 0
  frame:SetScript("OnUpdate", function(_, dt)
    acc = acc + dt
    if acc < 1 then return end
    acc = 0
    local p = UI.current and UI.panels[UI.current]
    if p and p.tick and p.frame and p.frame:IsShown() then p.tick(p.frame) end
  end)

  tinsert(UISpecialFrames, "MidasFrame")
  frame:Hide()
end

-- Layout differs when docked into another frame (no title strip, tabs and content sit higher).
local function layout(docked)
  placeTabs(docked and -6 or -38)
  frame.content:ClearAllPoints()
  frame.content:SetPoint("TOPLEFT", 10, docked and -36 or -68)
  frame.content:SetPoint("BOTTOMRIGHT", -10, 10)
  frame.title:SetShown(not docked)
  frame.drag:SetShown(not docked)
  frame.close:SetShown(not docked)
end

local function setSpecial(on)
  for i = #UISpecialFrames, 1, -1 do
    if UISpecialFrames[i] == "MidasFrame" then table.remove(UISpecialFrames, i) end
  end
  if on then tinsert(UISpecialFrames, "MidasFrame") end
end

-- Dock as an overlay on a host frame's content area (used for the auction house tab).
function UI.Dock(host, key)
  if not frame then build() end
  UI.docked = host
  frame:SetParent(host)
  frame:SetFrameStrata(host:GetFrameStrata())
  frame:SetFrameLevel(host:GetFrameLevel() + 50)
  frame:ClearAllPoints()
  -- start just under the AH title bar so Blizzard's own sub-tabs and refresh icon are covered
  frame:SetPoint("TOPLEFT", host, "TOPLEFT", 3, -26)
  frame:SetPoint("BOTTOMRIGHT", host, "BOTTOMRIGHT", -3, 3)
  setSpecial(false)   -- Escape should close the auction house, not just our overlay
  layout(true)
  frame:Show()
  UI.Select(key or defaultTab("ah"))
  if UI.onDockChanged then UI.onDockChanged(true) end
end

function UI.Undock(hide, key)
  if not frame then build() end
  if not UI.docked then
    if not hide then frame:Show(); UI.Select(key or defaultTab("window")) end
    return
  end
  UI.docked = nil
  frame:SetParent(UIParent)
  frame:SetFrameStrata("HIGH")
  frame:ClearAllPoints()
  frame:SetSize(WIDTH, HEIGHT)
  local pos = MidasDB.settings and MidasDB.settings.pos
  if pos then frame:SetPoint(pos[1], UIParent, pos[1], pos[2], pos[3]) else frame:SetPoint("CENTER") end
  setSpecial(true)
  layout(false)
  frame:SetShown(not hide)
  if UI.onDockChanged then UI.onDockChanged(false) end
  if not hide then UI.Select(key or defaultTab("window")) end
end

function UI.Toggle(key)
  if not frame then build() end
  if UI.docked then UI.Undock(true); return end
  if frame:IsShown() and (not key or key == UI.current) then
    frame:Hide()
  else
    frame:Show()
    UI.Select(key or defaultTab("window"))
  end
end

function UI.Frame() return frame end
