local _, ns = ...

-- Reports which APIs exist on this client so we know what to build against.
local GLOBALS = {
  "QueryAuctionItems", "GetNumAuctionItems", "GetAuctionItemInfo", "GetOwnerAuctionItems",
  "PostAuction", "StartAuction", "CancelAuction", "ClickAuctionSellItemButton",
  "GetTradeSkillInfo", "GetNumTradeSkills", "SendMail", "GetInboxItem", "ItemLocation",
  -- character snapshots (Chars.lua)
  "GetProfessions", "GetProfessionInfo", "GetNumSkillLines", "GetSkillLineInfo", "GetInboxNumItems",
  "GetInboxHeaderInfo", "UnitClass", "UnitRace", "UnitLevel", "GetMoney",
  -- vendor prices (Vendor.lua)
  "GetMerchantNumItems", "GetMerchantItemInfo", "GetMerchantItemID", "GetMerchantItemLink",
}
-- Container numbering differs between clients; Chars.lua reads these to find the bag and bank ids.
local CONSTANTS = { "NUM_BAG_SLOTS", "NUM_REAGENTBAG_SLOTS", "NUM_BANKBAGSLOTS", "BANK_CONTAINER",
  "REAGENTBANK_CONTAINER", "ATTACHMENTS_MAX_RECEIVE" }
local NAMESPACES = {
  C_AuctionHouse = { "SendBrowseQuery", "SendSearchQuery", "ReplicateItems", "GetNumReplicateItems",
    "GetReplicateItemInfo", "PostItem", "PostCommodity", "CancelAuction", "GetOwnedAuctions",
    "GetNumCommoditySearchResults", "GetCommoditySearchResultInfo", "GetItemSearchResultInfo",
    "GetBrowseResults", "RequestOwnedAuctions",
    -- needed for live group search / refresh
    "MakeItemKey", "GetItemKeyInfo", "GetItemKeyFromItem", "GetItemCommodityStatus", "QueryOwnedAuctions",
    "GetNumItemSearchResults", "HasSearchResults", "RequestMoreCommoditySearchResults", "RequestMoreItemSearchResults",
    "GetCommoditySearchResultsQuantity", "HasFullCommoditySearchResults", "HasFullItemSearchResults",
    "IsThrottledMessageSystemReady", "HasFullBrowseResults", "RequestMoreBrowseResults", "HasMoreBrowseResults",
    "StartCommoditiesPurchase", "ConfirmCommoditiesPurchase", "CancelCommoditiesPurchase", "PlaceBid",
    "GetNumBidTypes", "GetBidInfo", "GetAvailablePostCount", "CalculateCommodityDeposit", "CalculateItemDeposit" },
  C_TradeSkillUI = { "GetRecipeInfo", "GetRecipeSchematic", "GetAllRecipeIDs", "GetBaseProfessionInfo" },
  C_Container = { "GetContainerItemInfo", "GetContainerNumSlots" },
  C_MerchantFrame = { "GetItemInfo", "GetNumJunkItems" },
  C_Item = { "GetItemInfo" },
}

function ns.RunProbe()
  local r = { time = time(), build = { GetBuildInfo() }, project = WOW_PROJECT_ID,
              globals = {}, namespaces = {} }
  for _, name in ipairs(GLOBALS) do r.globals[name] = type(_G[name]) end
  r.constants = {}
  for _, name in ipairs(CONSTANTS) do r.constants[name] = tostring(_G[name]) end
  if Enum and type(Enum.BagIndex) == "table" then
    local vals = {}
    for k, v in pairs(Enum.BagIndex) do vals[#vals + 1] = tostring(k) .. "=" .. tostring(v) end
    table.sort(vals)
    r.constants.BagIndex = table.concat(vals, ", ")
  end
  for nsName, fns in pairs(NAMESPACES) do
    local t = _G[nsName]
    local out = { exists = type(t) == "table" }
    for _, fn in ipairs(fns) do out[fn] = (type(t) == "table") and type(t[fn]) or "no-namespace" end
    r.namespaces[nsName] = out
  end
  -- enums the live search will rely on
  r.enums = {}
  for _, name in ipairs({ "ItemCommodityStatus", "AuctionHouseSortOrder", "AuctionHouseFilter", "AuctionHouseTimeLeftBand" }) do
    local e = Enum and Enum[name]
    if type(e) == "table" then
      local vals = {}
      for k, v in pairs(e) do vals[#vals + 1] = tostring(k) .. "=" .. tostring(v) end
      table.sort(vals)
      r.enums[name] = table.concat(vals, ", ")
    else
      r.enums[name] = "missing"
    end
  end
  -- deposits per duration index for a few items: how the game scales deposit tells what 1/2/3 mean in hours
  r.deposits = {}
  if C_AuctionHouse.CalculateCommodityDeposit then
    for _, id in ipairs({ 4306, 4338, 2447 }) do
      local row = {}
      for d = 1, 3 do
        local ok, v = pcall(C_AuctionHouse.CalculateCommodityDeposit, id, d, 200)
        row[#row + 1] = ok and tostring(v) or ("error: " .. tostring(v))
      end
      r.deposits[tostring(id)] = table.concat(row, " / ")
    end
  end
  r.postDurations = {}
  for i, d in ipairs(ns.Post and ns.Post.durations or {}) do r.postDurations[i] = d.value .. "=" .. d.label end
  MidasDB.probe = r
  ns.Print(("build %s (%s), project id %s"):format(tostring(r.build[1]), tostring(r.build[2]), tostring(r.project)))
  for k, v in pairs(r.namespaces) do ns.Print(k, v.exists and "present" or "MISSING") end
  ns.Print("full results saved; /reload to flush to disk")
end

-- Dump the structure of Blizzard's AuctionHouseFrame so a Midas tab can be attached to it correctly.
local function describe(v)
  local t = type(v)
  if t == "table" then
    local ot = v.GetObjectType and v:GetObjectType()
    if ot then
      local name = v.GetName and v:GetName() or "?"
      return ot .. ":" .. tostring(name)
    end
    return "table"
  end
  return t
end

function ns.ProbeAHFrame()
  local f = _G.AuctionHouseFrame
  if not f then return ns.Print("AuctionHouseFrame not found (open the AH first)") end
  local out = { fields = {}, children = {}, tabSystem = {} }
  for k, v in pairs(f) do
    if type(k) == "string" then out.fields[k] = describe(v) end
  end
  for i, c in ipairs({ f:GetChildren() }) do
    local w, h = c:GetSize()
    out.children[i] = ("%s %s %dx%d shown=%s"):format(c:GetObjectType(), tostring(c:GetName()), w or 0, h or 0, tostring(c:IsShown()))
  end
  local fw, fh = f:GetSize()
  out.size = ("%dx%d"):format(fw, fh)
  out.mixinFunctions = {}
  for k, v in pairs(f) do
    if type(v) == "function" and type(k) == "string" then out.mixinFunctions[#out.mixinFunctions + 1] = k end
  end
  table.sort(out.mixinFunctions)
  for _, name in ipairs({ "TabSystem", "Tabs", "tabs", "displayModeTabs" }) do
    local t = f[name]
    if type(t) == "table" then
      out.tabSystem[name] = {}
      for k, v in pairs(t) do out.tabSystem[name][tostring(k)] = describe(v) end
    end
  end
  for _, g in ipairs({ "AuctionHouseFrameBuyTab", "AuctionHouseFrameSellTab", "AuctionHouseFrameAuctionsTab", "AuctionHouseFrameTab1" }) do
    out["global_" .. g] = _G[g] and describe(_G[g]) or "nil"
  end
  -- second level: how tabs / display modes are defined and positioned
  local function pts(fr)
    local r = {}
    for i = 1, fr:GetNumPoints() do
      local p, rel, rp, x, y = fr:GetPoint(i)
      r[#r + 1] = ("%s->%s:%s %d,%d"):format(p, rel and (rel.GetName and rel:GetName() or "?") or "nil", tostring(rp), x or 0, y or 0)
    end
    return table.concat(r, " | ")
  end
  out.displayMode = tostring(f.displayMode)
  out.selectedTab, out.numTabs = tostring(f.selectedTab), tostring(f.numTabs)
  out.displayModeEnum = {}
  if _G.AuctionHouseFrameDisplayMode then
    for k, v in pairs(_G.AuctionHouseFrameDisplayMode) do out.displayModeEnum[tostring(k)] = type(v) == "table" and ("{" .. table.concat(v, ",") .. "}") or tostring(v) end
  end
  out.tabsForDisplayMode = {}
  for k, v in pairs(f.tabsForDisplayMode or {}) do out.tabsForDisplayMode[tostring(k)] = type(v) == "table" and ("{" .. table.concat(v, ",") .. "}") or tostring(v) end
  out.tabDetails = {}
  for i, t in pairs(f.Tabs or {}) do
    out.tabDetails[tostring(i)] = ("%s id=%s text=%s points=[%s] size=%dx%d"):format(
      tostring(t.GetName and t:GetName()), tostring(t.GetID and t:GetID()), tostring(t.GetText and t:GetText()),
      pts(t), t:GetWidth() or 0, t:GetHeight() or 0)
  end
  out.childPoints = {}
  for i, c in ipairs({ f:GetChildren() }) do out.childPoints[i] = pts(c) end
  out.hasFunctions = {}
  for _, name in ipairs({ "AddTab", "AddNamedTab", "SetTab", "SetTabs", "SelectTab", "GetTabButton", "SetDisplayMode", "OnTabSelected" }) do
    out.hasFunctions[name] = type(f[name])
  end
  MidasDB.ahFrame = out
  ns.Print("AH frame structure saved; /reload to flush to disk")
end
