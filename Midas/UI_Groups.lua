local _, ns = ...
local UI = ns.UI
local G = ns.Groups

local panel = { sel = nil, scanRows = nil }

local function ahKey()
  local cur = ns.IsAHOpen() and ns.CurrentAHKey()
  if cur and MidasDB.prices and MidasDB.prices[cur] then return cur end
  return MidasDB.activeAH
end

local function currentRows()
  return ns.Query.Rows(ahKey(), ns.ItemName)
end

local function refresh()
  if not panel.glist then return end
  panel.scanRows = currentRows()

  -- group list
  local groups = {}
  for _, g in ipairs(G.All()) do groups[#groups + 1] = g end
  if panel.sel then
    local found = false
    for _, g in ipairs(groups) do if g == panel.sel then found = true end end
    if not found then panel.sel = nil end
  end
  if not panel.sel and #groups > 0 then panel.sel = groups[1] end
  panel.glist:SetData(groups, true)

  -- entry list for the selected group
  local g = panel.sel
  local view = {}
  if g then
    for i, e in ipairs(g.entries) do
      local v = { index = i, e = e }
      if e.type == "query" then v.matches = G.CountMatches(e.text, panel.scanRows) end
      view[#view + 1] = v
    end
    local resolved = #G.Resolve(g, panel.scanRows)
    local key = ahKey()
    panel.title:SetText(("%s  |cff999999(%d entries)|r"):format(g.name, #g.entries))
    panel.info:SetText(("Covers |cffffffff%d|r items%s"):format(resolved, key and (" in the " .. ns.AHLabel(key) .. " scan data") or ""))
  else
    panel.title:SetText("No group selected")
    panel.info:SetText("Create a group with New, then add items to it.")
  end
  panel.elist:SetData(view, true)
  for _, b in ipairs(panel.actions) do b:SetEnabled(g ~= nil) end
  panel.delete:SetEnabled(g ~= nil)
  local active = ns.Live.IsActive()
  panel.liveBtn:SetText(active and "Cancel search" or "Search live")
  panel.liveBtn:SetEnabled(active or (g ~= nil and ns.IsAHOpen()))
  panel.modeBtn:SetText(ns.S("liveMode") == "full" and "Mode: Full (every listing)" or "Mode: Fast (price + quantity)")
  panel.modeBtn:SetEnabled(not active)
  panel.empty:SetShown(g ~= nil and #view == 0)
end

ns.OnGroupsChanged = function()
  local p = UI.panels.groups
  if p and p.frame and p.frame:IsShown() then refresh() end
end

local function report(msg) ns.Print(msg); if panel.status then panel.status:SetText(msg) end end

local function newGroup(then_)
  UI.Prompt({ title = "New group", hint = "Give the group a name, for example Herbs or Flask ingredients." }, function(text)
    local g, err = G.Create(text)
    if not g then report(err); return end
    panel.sel = g
    refresh()
    if then_ then then_(g) end
  end)
end

-- Shared by the Prices tab: pick a group to add `ids` (and optionally save `queryText`) to.
function ns.GroupMenu(anchor, ids, queryText)
  local entries = {}
  for _, g in ipairs(G.All()) do
    entries[#entries + 1] = { text = ("Add %d items to %s"):format(#ids, g.name), value = { g = g, kind = "items" } }
    if queryText and queryText ~= "" then
      entries[#entries + 1] = { text = ("Save search to %s"):format(g.name), value = { g = g, kind = "query" } }
    end
  end
  entries[#entries + 1] = { text = "|cff55ff55New group from these items...|r", value = { kind = "new" } }
  UI.Menu(anchor, entries, function(v)
    if v.kind == "new" then
      newGroup(function(g) report(("Added %d items to %s."):format(G.AddItems(g, ids), g.name)); ns.OnGroupsChanged() end)
    elseif v.kind == "items" then
      report(("Added %d new items to %s."):format(G.AddItems(v.g, ids), v.g.name))
      ns.OnGroupsChanged()
    else
      report(G.AddQuery(v.g, queryText) and ("Saved search to " .. v.g.name .. ".") or "That search is already in the group.")
      ns.OnGroupsChanged()
    end
  end)
end

-- Pick specific items out of your bags to add to a group.
local picker
local function updatePickerButtons()
  local n = 0
  for _ in pairs(picker.sel) do n = n + 1 end
  picker.add:SetText(("Add selected (%d)"):format(n))
  picker.add:SetEnabled(n > 0)
end

local function buildPicker()
  picker = UI.Box(UIParent, "MidasBagPicker", 0.05, 0.05, 0.07, 0.99)
  picker:SetFrameStrata("FULLSCREEN_DIALOG")
  picker:SetSize(460, 460)
  picker:SetPoint("CENTER", UIParent, "CENTER", 0, 20)
  picker:EnableMouse(true)
  picker.title = UI.Text(picker, "", "GameFontNormalLarge")
  picker.title:SetPoint("TOPLEFT", 14, -12)
  local hint = UI.Text(picker, "Click items to select them. Dimmed items are already in the group.", "GameFontHighlightSmall")
  hint:SetPoint("TOPLEFT", 14, -38)
  hint:SetTextColor(0.7, 0.7, 0.7)

  local area = CreateFrame("Frame", nil, picker)
  area:SetPoint("TOPLEFT", 10, -62)
  area:SetPoint("BOTTOMRIGHT", -10, 46)
  picker.list = UI.List(area, {
    rowHeight = 22, rows = 20,
    build = function(row)
      row.mark = row:CreateTexture(nil, "ARTWORK")
      row.mark:SetSize(14, 14)
      row.mark:SetPoint("LEFT", 6, 0)
      row.mark:SetColorTexture(0.3, 1, 0.4, 1)
      row.box = row:CreateTexture(nil, "BACKGROUND")
      row.box:SetSize(16, 16)
      row.box:SetPoint("LEFT", 5, 0)
      row.box:SetColorTexture(1, 1, 1, 0.15)
      row.icon = row:CreateTexture(nil, "ARTWORK")
      row.icon:SetSize(18, 18)
      row.icon:SetPoint("LEFT", 28, 0)
      row.text = UI.Text(row, "", "GameFontHighlight")
      row.text:SetPoint("LEFT", 52, 0)
      row.text:SetWidth(290)
      row.count = UI.Text(row, "", "GameFontHighlightSmall")
      row.count:SetPoint("RIGHT", -20, 0)
      row:SetScript("OnClick", function(self)
        local d = self.data
        if not d or d.have then return end
        if picker.sel[d.id] then picker.sel[d.id] = nil else picker.sel[d.id] = true end
        picker.list:Refresh()
        updatePickerButtons()
      end)
      row:SetScript("OnEnter", function(self)
        if self.data then
          GameTooltip:SetOwner(self, "ANCHOR_CURSOR_RIGHT")
          GameTooltip:SetHyperlink("item:" .. self.data.id)
          GameTooltip:Show()
        end
      end)
      row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end,
    update = function(row, d)
      row.data = d
      row.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(d.id) or 134400)
      row.mark:SetShown(picker.sel[d.id] and true or false)
      row.text:SetText((d.have and "|cff777777" or "") .. d.name .. (d.have and "  (in group)" or ""))
      row.count:SetText("x" .. d.count)
      row.icon:SetDesaturated(d.have and true or false)
    end,
  })

  picker.all = UI.Button(picker, "Select all", 90, 24, function()
    for _, d in ipairs(picker.items) do if not d.have then picker.sel[d.id] = true end end
    picker.list:Refresh(); updatePickerButtons()
  end)
  picker.all:SetPoint("BOTTOMLEFT", 12, 12)
  picker.clear = UI.Button(picker, "Clear", 70, 24, function()
    picker.sel = {}
    picker.list:Refresh(); updatePickerButtons()
  end)
  picker.clear:SetPoint("LEFT", picker.all, "RIGHT", 6, 0)
  picker.cancel = UI.Button(picker, "Cancel", 80, 24, function() picker:Hide() end)
  picker.cancel:SetPoint("BOTTOMRIGHT", -12, 12)
  picker.add = UI.Button(picker, "Add selected (0)", 140, 24, function()
    local ids = {}
    for _, d in ipairs(picker.items) do if picker.sel[d.id] then ids[#ids + 1] = d.id end end
    local g = picker.group
    picker:Hide()
    if g and #ids > 0 then
      report(("Added %d items from your bags to %s."):format(G.AddItems(g, ids), g.name))
      ns.OnGroupsChanged()
    end
  end)
  picker.add:SetPoint("RIGHT", picker.cancel, "LEFT", -6, 0)
  tinsert(UISpecialFrames, "MidasBagPicker")
  picker:Hide()
end

local function openBagPicker(g)
  local items = G.BagStacks()
  if #items == 0 then return report("No tradable items found in your bags.") end
  if not picker then buildPicker() end
  local have = {}
  for _, e in ipairs(g.entries) do if e.type == "item" then have[e.id] = true end end
  for _, it in ipairs(items) do
    it.have = have[it.id]
    it.name = ns.ItemName(it.id) or (C_Item.GetItemNameByID and C_Item.GetItemNameByID(it.id)) or ("item:" .. it.id)
  end
  table.sort(items, function(a, b) return a.name:lower() < b.name:lower() end)
  picker.items, picker.sel, picker.group = items, {}, g
  picker.title:SetText("Pick items from your bags: " .. g.name)
  picker.list:SetData(items)
  updatePickerButtons()
  picker:Show()
end

UI.RegisterPanel("groups", "Groups", function(f)
  panel.actions = {}

  -- left: group list
  local gh = UI.Text(f, "Groups", "GameFontNormalLarge")
  gh:SetPoint("TOPLEFT", 14, -12)
  local new = UI.Button(f, "New", 80, 22, function() newGroup() end)
  new:SetPoint("TOPLEFT", 14, -40)
  local confirmUntil = 0
  panel.delete = UI.Button(f, "Delete", 80, 22, function(self)
    if not panel.sel then return end
    if GetTime() > confirmUntil then
      confirmUntil = GetTime() + 3
      self:SetText("Sure?")
      C_Timer.After(3, function() self:SetText("Delete") end)
      return
    end
    confirmUntil = 0
    self:SetText("Delete")
    report("Deleted group " .. panel.sel.name .. ".")
    G.Delete(panel.sel)
    panel.sel = nil
    refresh()
  end)
  panel.delete:SetPoint("LEFT", new, "RIGHT", 6, 0)

  local garea = CreateFrame("Frame", nil, f)
  garea:SetPoint("TOPLEFT", 6, -70)
  garea:SetPoint("BOTTOMLEFT", 6, 6)
  garea:SetWidth(226)
  panel.glist = UI.List(garea, {
    rowHeight = 24, rows = 20,
    build = function(row)
      row.bg = row:CreateTexture(nil, "BACKGROUND")
      row.bg:SetAllPoints()
      row.bg:SetColorTexture(1, 0.82, 0, 0.18)
      row.text = UI.Text(row, "", "GameFontHighlight")
      row.text:SetPoint("LEFT", 8, 0)
      row.text:SetWidth(190)
      row:SetScript("OnClick", function(self) panel.sel = self.group; refresh() end)
    end,
    update = function(row, g)
      row.group = g
      row.text:SetText(("%s  |cff999999(%d)|r"):format(g.name, #g.entries))
      row.bg:SetShown(g == panel.sel)
    end,
  })

  -- right: selected group
  panel.title = UI.Text(f, "", "GameFontNormalLarge")
  panel.title:SetPoint("TOPLEFT", 246, -12)

  local function actionBtn(text, w, anchor, onClick)
    local b = UI.Button(f, text, w, 22, onClick)
    if anchor then b:SetPoint("LEFT", anchor, "RIGHT", 6, 0) else b:SetPoint("TOPLEFT", 246, -40) end
    panel.actions[#panel.actions + 1] = b
    return b
  end

  local bags = actionBtn("Pick from bags", 120, nil, function()
    if panel.sel then openBagPicker(panel.sel) end
  end)

  local paste = actionBtn("Paste names", 100, bags, function()
    local g = panel.sel
    if not g then return end
    UI.Prompt({ title = "Add items to " .. g.name, multiline = true, accept = "Add",
      hint = "One per line, or comma separated: item names, item ids, or item links. Names are looked up in the items Midas has seen (open the Prices tab so names can load)." },
      function(text)
        local ids, missing = G.ParseNames(text)
        local msg = ("Added %d new items to %s."):format(G.AddItems(g, ids), g.name)
        if #missing > 0 then
          local shown = {}
          for i = 1, math.min(#missing, 4) do shown[i] = missing[i] end
          msg = msg .. (" %d not found: %s%s"):format(#missing, table.concat(shown, ", "), #missing > 4 and ", ..." or "")
        end
        report(msg)
        refresh()
      end)
  end)

  local search = actionBtn("Add search", 100, paste, function()
    local g = panel.sel
    if not g then return end
    UI.Prompt({ title = "Add a saved search to " .. g.name, accept = "Add",
      hint = "Uses the same syntax as the Prices tab, e.g.  t:herb mv>5g   or   t:flask qty>20   The group follows your scan data automatically." },
      function(text)
        if G.AddQuery(g, text) then
          report(("Saved search added (%d items match your current data)."):format(G.CountMatches(text, currentRows())))
        else
          report("Nothing added (empty or already in the group).")
        end
        refresh()
      end)
  end)

  actionBtn("Rename", 80, search, function()
    local g = panel.sel
    if not g then return end
    UI.Prompt({ title = "Rename group", text = g.name }, function(text)
      local ok, err = G.Rename(g, text)
      if not ok then report(err) end
      refresh()
    end)
  end)

  -- live search controls
  panel.liveBtn = UI.Button(f, "Search live", 130, 24, function()
    if ns.Live.IsActive() then ns.Live.Cancel(); ns.OnGroupsChanged(); return end
    local g = panel.sel
    if not g then return end
    if not ns.IsAHOpen() then return report("Open the auction house first.") end
    local ids = G.Resolve(g, currentRows())
    if #ids == 0 then return report("This group has no items yet.") end
    ns.Live.Start(ids, ns.S("liveMode"))
    ns.OnGroupsChanged()
  end)
  panel.liveBtn:SetPoint("TOPLEFT", 246, -68)
  panel.modeBtn = UI.Button(f, "", 250, 24, function()
    ns.SetS("liveMode", ns.S("liveMode") == "fast" and "full" or "fast")
    ns.OnGroupsChanged()
  end)
  panel.modeBtn:SetPoint("LEFT", panel.liveBtn, "RIGHT", 8, 0)
  panel.barBg = f:CreateTexture(nil, "BACKGROUND")
  panel.barBg:SetPoint("TOPLEFT", 246, -122)
  panel.barBg:SetSize(470, 8)
  panel.barBg:SetColorTexture(1, 1, 1, 0.08)
  panel.bar = CreateFrame("StatusBar", nil, f)
  panel.bar:SetPoint("TOPLEFT", 246, -122)
  panel.bar:SetSize(470, 8)
  panel.bar:SetStatusBarTexture("Interface\\Buttons\\WHITE8x8")
  panel.bar:SetStatusBarColor(0.7, 0.5, 1, 0.9)
  panel.bar:SetMinMaxValues(0, 1)
  panel.bar:Hide()
  panel.barBg:Hide()
  ns.Live.OnProgress = function(frac, text, clear)
    if not panel.bar then return end
    if clear then panel.bar:Hide(); panel.barBg:Hide(); return end
    panel.barBg:Show(); panel.bar:Show(); panel.bar:SetValue(frac or 0)
    if text then panel.status:SetText(text) end
  end

  panel.info = UI.Text(f, "", "GameFontHighlight")
  panel.info:SetPoint("TOPLEFT", 246, -98)
  panel.status = UI.Text(f, "", "GameFontHighlightSmall")
  panel.status:SetPoint("BOTTOMLEFT", 246, 8)
  panel.status:SetWidth(480)
  panel.status:SetTextColor(0.7, 0.7, 0.7)

  local earea = CreateFrame("Frame", nil, f)
  earea:SetPoint("TOPLEFT", 240, -138)
  earea:SetPoint("BOTTOMRIGHT", -6, 28)
  panel.elist = UI.List(earea, {
    rowHeight = 24, rows = 20,
    build = function(row)
      row.icon = row:CreateTexture(nil, "ARTWORK")
      row.icon:SetSize(18, 18)
      row.icon:SetPoint("LEFT", 6, 0)
      row.text = UI.Text(row, "", "GameFontHighlight")
      row.text:SetPoint("LEFT", 30, 0)
      row.text:SetWidth(330)
      row.tag = UI.Text(row, "", "GameFontHighlightSmall")
      row.tag:SetPoint("LEFT", 366, 0)
      row.tag:SetWidth(90)
      row.remove = UI.Button(row, "x", 24, 18, function(self)
        local r = self:GetParent()
        if panel.sel and r.index then G.RemoveEntry(panel.sel, r.index); refresh() end
      end)
      row.remove:SetPoint("RIGHT", -4, 0)
      row:SetScript("OnEnter", function(self)
        if self.itemID then
          GameTooltip:SetOwner(self, "ANCHOR_CURSOR_RIGHT")
          GameTooltip:SetHyperlink("item:" .. self.itemID)
          GameTooltip:Show()
        end
      end)
      row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end,
    update = function(row, d)
      row.index = d.index
      if d.e.type == "item" then
        row.itemID = d.e.id
        row.icon:SetTexture(C_Item.GetItemIconByID and C_Item.GetItemIconByID(d.e.id) or 134400)
        row.text:SetText(ns.ItemName(d.e.id) or ("item:" .. d.e.id))
        row.tag:SetText("|cff999999item|r")
      else
        row.itemID = nil
        row.icon:SetTexture(nil)
        row.text:SetText("|cffffd100search:|r " .. d.e.text)
        row.tag:SetText(("|cff999999%d matches|r"):format(d.matches or 0))
      end
    end,
  })
  panel.empty = UI.Text(f, "This group is empty. Pick items from your bags, paste names, add a saved search, or use \"Add to group\" on the Prices tab.", "GameFontHighlight")
  panel.empty:SetPoint("TOPLEFT", 250, -154)
  panel.empty:SetWidth(470)
  panel.empty:SetTextColor(0.6, 0.6, 0.6)
end, function() refresh() end)

local ev = CreateFrame("Frame")
ev:RegisterEvent("AUCTION_HOUSE_SHOW")
ev:RegisterEvent("AUCTION_HOUSE_CLOSED")
ev:SetScript("OnEvent", function() C_Timer.After(0.2, function() ns.OnGroupsChanged() end) end)
