local _, ns = ...
local UI = ns.UI

-- A "Midas" button on the auction house window. Clicking it docks the Midas window over the AH's
-- content area. Clicking any of Blizzard's tabs, or closing the AH, undocks it again.
local created = false

local function undock() if UI.docked then UI.Undock(true) end end

local function create()
  local host = _G.AuctionHouseFrame
  if created or not host then return end
  created = true

  -- Dark purple when idle; larger and gold while the Midas view is open.
  local tab = UI.Box(host, "MidasAHTab", 0.15, 0.08, 0.24, 1)
  tab:SetSize(80, 27)
  tab:SetFrameLevel(host:GetFrameLevel() + 120)   -- stay above other addons' buttons in the same row
  tab:EnableMouse(true)
  local hl = tab:CreateTexture(nil, "HIGHLIGHT")
  hl:SetAllPoints()
  hl:SetColorTexture(1, 1, 1, 0.08)
  local fs = tab:CreateFontString(nil, "OVERLAY", "GameFontNormal")
  fs:SetPoint("CENTER", 0, 0)
  fs:SetText("Midas")
  local function setSelected(on)
    if on then
      tab:SetSize(96, 33)
      tab:SetBackdropColor(0.42, 0.32, 0.07, 1)
      tab:SetBackdropBorderColor(1, 0.82, 0, 1)
      fs:SetTextColor(1, 1, 1)
    else
      tab:SetSize(80, 27)
      tab:SetBackdropColor(0.15, 0.08, 0.24, 1)
      tab:SetBackdropBorderColor(0.45, 0.28, 0.7, 1)
      fs:SetTextColor(0.78, 0.65, 1)
    end
  end
  setSelected(false)
  UI.onDockChanged = setSelected

  -- sit in the same chain as Blizzard's tabs; if Auctionator is loaded its extra tabs occupy that
  -- spot, so go to the far right instead
  local last = _G.AuctionHouseFrameAuctionsTab
  local auctionator = C_AddOns and C_AddOns.IsAddOnLoaded and C_AddOns.IsAddOnLoaded("Auctionator")
  if last and not auctionator then
    tab:SetPoint("TOPLEFT", last, "TOPRIGHT", 0, 0)   -- top edge fixed: selecting grows it downward
  else
    tab:SetPoint("TOPRIGHT", host, "BOTTOMRIGHT", -20, 1)   -- top edge fixed: selecting grows it downward and to the left
  end
  tab:SetScript("OnMouseUp", function(_, button)
    if button ~= "LeftButton" then return end
    if UI.docked then UI.Undock(true) else UI.Dock(host) end
  end)

  -- leaving the Midas view whenever Blizzard switches its own display mode or a tab is clicked
  if host.SetDisplayMode then hooksecurefunc(host, "SetDisplayMode", undock) end
  for _, name in ipairs({ "AuctionHouseFrameBuyTab", "AuctionHouseFrameSellTab", "AuctionHouseFrameAuctionsTab" }) do
    local t = _G[name]
    if t and t.HookScript then t:HookScript("OnClick", undock) end
  end
end

local f = CreateFrame("Frame")
f:RegisterEvent("AUCTION_HOUSE_SHOW")
f:RegisterEvent("AUCTION_HOUSE_CLOSED")
f:SetScript("OnEvent", function(_, event)
  if event == "AUCTION_HOUSE_SHOW" then create() else undock() end
end)
