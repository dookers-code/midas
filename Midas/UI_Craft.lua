local _, ns = ...
local UI = ns.UI
local R = ns.Crafts

-- Craft tab: every recipe this character has recorded, priced from the auction house.
--   cost = reagents at market value; sells for = product at market value x amount, minus the 5% AH cut.
-- Recipes are recorded by opening a profession window (Crafts.lua). Hover a row for the reagent breakdown.
local panel = { sortBy = "profit", desc = true, knownOnly = true, prof = nil, data = {} }
ns.CraftPanel = panel   -- for the smoke test

local COLUMNS = {   -- key, label, x, width, justify
  { "name", "Recipe", 8, 228, "LEFT" },
  { "prof", "Profession", 240, 76, "LEFT" },
  { "cost", "Cost", 318, 96, "RIGHT" },
  { "sale", "Sells for", 416, 96, "RIGHT" },
  { "profit", "Profit", 514, 104, "RIGHT" },
  { "margin", "Margin", 620, 56, "RIGHT" },
  { "listed", "Listed", 678, 64, "RIGHT" },
}

local function myGUID() return UnitGUID and UnitGUID("player") end

local function profit(v)
  if v == nil then return "|cff999999?|r" end
  if v >= 0 then return "|cff55ff55" .. ns.Money(v) .. "|r" end
  return "|cffff6666-|r" .. ns.Money(-v)
end

local function percent(m)
  if m == nil then return "" end
  local p = math.floor(m * 100 + 0.5)
  return (p >= 0 and "|cff55ff55" or "|cffff6666") .. p .. "%|r"
end

local function itemName(id)
  return (ns.ItemName and ns.ItemName(id)) or (MidasDB.names and MidasDB.names[id]) or ("item " .. tostring(id))
end

local function refresh()
  if not panel.list then return end
  local key, db = R.PriceDB()
  local rows = R.Rows(myGUID(), db, { knownOnly = panel.knownOnly, prof = panel.prof })
  R.Sort(rows, panel.sortBy, panel.desc)
  panel.data = rows
  panel.list:SetData(rows, true)

  local good, priced = 0, 0
  for _, r in ipairs(rows) do
    if r.profit then priced = priced + 1; if r.profit > 0 then good = good + 1 end end
  end
  local char = MidasDB.recipes and MidasDB.recipes[myGUID() or ""]
  if not char then
    panel.summary:SetText("|cffff9900No recipes recorded for this character yet: open a profession window.|r")
  else
    panel.summary:SetText(("%d recipes, %d profitable, %d unpriced  |cff999999prices: %s|r"):format(
      #rows, good, #rows - priced, key and ns.AHLabel(key) or "no AH scanned yet"))
  end
  panel.profBtn:SetText((panel.prof or "All professions") .. " v")
  for _, h in ipairs(panel.heads) do
    local arrow = (h.key == panel.sortBy) and (panel.desc and " v" or " ^") or ""
    h.text:SetText(h.label .. arrow)
  end
end
ns.OnCraftsChanged = function()
  local p = UI.panels.craft
  if p and p.frame and p.frame:IsShown() then refresh() end
end

local function pickProfession(anchor)
  local entries = { { text = "All professions", value = false } }
  local char = MidasDB.recipes and MidasDB.recipes[myGUID() or ""]
  local names = {}
  for name in pairs(char and char.profs or {}) do names[#names + 1] = name end
  table.sort(names)
  for _, n in ipairs(names) do entries[#entries + 1] = { text = n, value = n } end
  UI.Menu(anchor, entries, function(v) panel.prof = v or nil; refresh() end)
end

-- Hover: reagent by reagent, then the product, so the numbers can be checked.
local function showTooltip(row)
  local d = row.data
  if not d then return end
  local tip = GameTooltip
  tip:SetOwner(row, "ANCHOR_CURSOR_RIGHT")
  tip:AddLine(d.name, 1, 0.82, 0)
  tip:AddLine(d.prof .. (d.recipe.learned and "" or "  |cffff6666(not known)|r"), 0.7, 0.7, 0.7)
  tip:AddLine(" ")
  for _, p in ipairs(d.parts) do
    local right = p.each and ns.Money(p.each * p.q) or "|cffff6666no price|r"
    local each = (p.each and p.q > 1) and ("  |cff999999(" .. ns.Money(p.each) .. " each)|r") or ""
    tip:AddDoubleLine(("%dx %s%s"):format(p.q, itemName(p.id), each), right, 1, 1, 1, 1, 1, 1)
  end
  tip:AddDoubleLine("Cost", ns.Money(d.cost) .. (#d.missing > 0 and " |cffff6666+ ?|r" or ""), 1, 0.82, 0, 1, 1, 1)
  tip:AddLine(" ")
  local made = d.amount and d.amount ~= 1 and ("%g x "):format(d.amount) or ""
  tip:AddDoubleLine("Makes " .. made .. itemName(d.recipe.out),
    d.sale and ns.Money(d.sale) or "|cffff6666no price|r", 1, 1, 1, 1, 1, 1)
  tip:AddLine("|cff999999after the 5% auction house cut" ..
    (d.seen and (", scanned " .. ns.Ago(d.seen)) or "") .. "|r")
  tip:AddDoubleLine("Profit", profit(d.profit), 1, 0.82, 0, 1, 1, 1)
  tip:Show()
end

UI.RegisterPanel("craft", "Craft", function(f)
  panel.profBtn = UI.Button(f, "All professions v", 150, 22, function(self) pickProfession(self) end)
  panel.profBtn:SetPoint("TOPLEFT", 10, -10)

  panel.known = CreateFrame("CheckButton", nil, f, "UICheckButtonTemplate")
  panel.known:SetPoint("LEFT", panel.profBtn, "RIGHT", 10, 0)
  panel.known:SetSize(24, 24)
  panel.known:SetChecked(true)
  panel.known:SetScript("OnClick", function(self) panel.knownOnly = self:GetChecked() and true or false; refresh() end)
  local kl = UI.Text(f, "Known only", "GameFontNormal")
  kl:SetPoint("LEFT", panel.known, "RIGHT", 2, 0)

  panel.summary = UI.Text(f, "", "GameFontHighlightSmall")
  panel.summary:SetPoint("LEFT", kl, "RIGHT", 16, 0)
  panel.summary:SetPoint("RIGHT", f, "RIGHT", -12, 0)

  -- column headers; click one to sort by it, click again to flip the order
  panel.heads = {}
  for _, c in ipairs(COLUMNS) do
    local key, label, x, w, justify = c[1], c[2], c[3], c[4], c[5]
    local b = CreateFrame("Button", nil, f)
    b:SetPoint("TOPLEFT", x, -40)
    b:SetSize(w, 18)
    b.text = UI.Text(b, label, "GameFontNormal")
    b.text:SetAllPoints()
    b.text:SetJustifyH(justify)
    local sortKey = (key == "prof" or key == "listed") and nil or key
    if sortKey then
      b:SetScript("OnClick", function()
        if panel.sortBy == sortKey then panel.desc = not panel.desc
        else panel.sortBy = sortKey; panel.desc = sortKey ~= "name" end
        refresh()
      end)
    end
    panel.heads[#panel.heads + 1] = { key = sortKey, label = label, text = b.text }
  end

  local area = CreateFrame("Frame", nil, f)
  area:SetPoint("TOPLEFT", 6, -62)
  area:SetPoint("BOTTOMRIGHT", -6, 6)
  panel.list = UI.List(area, {
    rowHeight = 20, rows = 26,
    build = function(row)
      row.cells = {}
      for _, c in ipairs(COLUMNS) do
        local fs = UI.Text(row, "", "GameFontHighlight")
        fs:SetPoint("LEFT", c[3] - 6, 0)
        fs:SetWidth(c[4])
        fs:SetJustifyH(c[5])
        fs:SetWordWrap(false)
        row.cells[c[1]] = fs
      end
      row:SetScript("OnEnter", showTooltip)
      row:SetScript("OnLeave", function() GameTooltip:Hide() end)
    end,
    update = function(row, d)
      row.data = d
      local c = row.cells
      c.name:SetText((d.recipe.learned and "" or "|cff999999") .. d.name)
      c.prof:SetText("|cffaaaaaa" .. d.prof .. "|r")
      c.cost:SetText(#d.missing > 0 and "|cff999999?|r" or ns.Money(d.cost))
      c.sale:SetText(d.sale and ns.Money(d.sale) or "|cff999999?|r")
      c.profit:SetText(profit(d.profit))
      c.margin:SetText(percent(d.margin))
      c.listed:SetText(d.listed and ns.FmtNum(d.listed) or "")
    end,
  })
end, refresh)
