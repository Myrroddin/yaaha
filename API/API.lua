-- Exposes YAAHA's stable, read-only market, sale, breakdown, and crafting API.

local floor = math.floor
local format = string.format
local LibStub = LibStub
local next = next
local pairs = pairs
local sort = table.sort
local tostring = tostring
local type = type

local addon = LibStub("AceAddon-3.0"):GetAddon("YAAHA")
local usesSharedAuctionHouse = addon.usesSharedAuctionHouse
local saleCollector = addon:GetModule("SaleCollector")
local breakdownData = addon:GetModule("BreakdownData")
local dataProcessing = addon:GetModule("DataProcessing")
local professionScanner = addon:GetModule("ProfessionScanner")
local L = LibStub("AceLocale-3.0"):GetLocale("YAAHA")
local auctionDBModule

-- API versions are independent of addon releases. Increment this only when a
-- change to the public contract requires consumers to distinguish API behavior.
local API_VERSION = 1

---@alias YAAHA_API.AuctionHouseType "Alliance"|"Horde"|"Neutral"|"Shared"
---@alias YAAHA_API.DataUpdateSource "scan"|"sync"
---@alias YAAHA_API.DataUpdateEvent "AUCTION_HOUSE_DATA_UPDATED"
---@alias YAAHA_API.MarketValueSource "currentMarketValue"|"midweekMarketValue"|"weeklyMarketValue"|"biweeklyMarketValue"|"monthlyMarketValue"|"bimonthlyMarketValue"
---@alias YAAHA_API.PriceSource "minBid"|"minBuyout"|YAAHA_API.MarketValueSource|"crafting"|"reagentCost"|"breakdown"
---@alias YAAHA_API.BreakdownType "disenchanting"|"prospecting"|"milling"
---@alias YAAHA_API.AuctionHouseIterator fun(): integer?, YAAHA_API.ItemData?

---@class YAAHA_API.ItemData
---@field auctionCount? integer Number of listings in the current snapshot.
---@field auctionQuantity? integer Number of individual items in the current snapshot.
---@field lastScan? integer Server timestamp of the current item snapshot.
---@field minBid? integer Lowest payable per-unit bid in copper.
---@field minBuyout? integer Lowest per-unit buyout in copper.
---@field firstNonZeroMarketValue? integer First positive market value in copper, from the shortest available time frame.
---@field firstNonZeroMarketSource? YAAHA_API.MarketValueSource Field which supplied `firstNonZeroMarketValue`.
---@field currentMarketValue? integer Current-scan market value in copper.
---@field midweekMarketValue? integer Weighted rolling three-day market value in copper.
---@field weeklyMarketValue? integer Weighted rolling seven-day market value in copper.
---@field biweeklyMarketValue? integer Weighted rolling fourteen-day market value in copper.
---@field monthlyMarketValue? integer Weighted rolling thirty-day market value in copper.
---@field bimonthlyMarketValue? integer Weighted rolling sixty-day market value in copper.

---@class YAAHA_API.AuctionHouseStats
---@field lastScan integer Server timestamp of the latest complete snapshot.
---@field totalItems integer Number of distinct item IDs in the snapshot.
---@field totalListings integer Number of auction listings in the snapshot.

---@class YAAHA_API.BreakdownMaterial
---@field itemID integer Resulting material item ID.
---@field chance number Decimal probability of receiving this material.
---@field minQuantity integer Minimum possible quantity.
---@field maxQuantity integer Maximum possible quantity.
---@field expectedQuantity number Probability-adjusted expected quantity per breakdown operation.

---@class YAAHA_API.BreakdownResults
---@field breakdownType YAAHA_API.BreakdownType Applicable breakdown mechanic.
---@field requiredQuantity integer Input items consumed by one breakdown operation.
---@field requiredSkill integer Required profession skill.
---@field sampleCount integer Number of learned local and synchronized observations contributing to this result range.
---@field results YAAHA_API.BreakdownMaterial[] Possible material results per operation.

---@class YAAHA_API.PricedBreakdownMaterial: YAAHA_API.BreakdownMaterial
---@field marketValue integer Selected per-unit material value in copper.
---@field priceSource YAAHA_API.MarketValueSource Market-value source used for this material.
---@field expectedValue integer Probability-adjusted material value per breakdown operation in copper.
---@field missingPrice boolean Always false; an incomplete priced result is never exposed.

---@class YAAHA_API.PricedBreakdownResults
---@field expectedValue integer Complete expected breakdown value per input item in copper.
---@field breakdownType YAAHA_API.BreakdownType Applicable breakdown mechanic.
---@field requiredQuantity integer Input items consumed by one breakdown operation.
---@field requiredSkill integer Required profession skill.
---@field sampleCount integer Number of learned local and synchronized observations contributing to this result range.
---@field results YAAHA_API.PricedBreakdownMaterial[] Priced material results per operation.

---@alias YAAHA_API.MaterialValueSource "market"|"vendor"|"convert"|"crafting"|"derived"|"soulboundFallback"

---@class YAAHA_API.CraftingConversion
---@field itemID integer Converted source-material item ID.
---@field quantity number Source quantity required for one unit of the requested material.
---@field priceSource YAAHA_API.MarketValueSource Market source used to price the converted material.

---@class YAAHA_API.CraftingMaterial
---@field itemID integer Reagent item ID.
---@field quantity number Required quantity per recipe cast.
---@field unitValue integer Selected per-unit value in copper.
---@field totalValue integer Selected value of the required quantity in copper.
---@field source YAAHA_API.MaterialValueSource Source which supplied the reagent's lowest value.
---@field resourcefulnessEligible boolean Whether this required reagent contributes to expected Resourcefulness savings.
---@field conversion? YAAHA_API.CraftingConversion Single-source conversion details when `source` is `"convert"`; absent for averaged conversion families.
---@field crafting? YAAHA_API.CraftingResult Nested recipe details when `source` is `"crafting"`.

---@class YAAHA_API.CraftingResult
---@field value integer Per-unit crafting value in copper.
---@field totalReagentValue integer Raw reagent value for one recipe cast in copper, before Resourcefulness.
---@field expectedReagentValue integer Expected reagent value after Resourcefulness.
---@field resourcefulnessSavings integer Expected Resourcefulness savings per cast in copper.
---@field outputQuantity number Base average number of items produced per cast.
---@field effectiveOutputQuantity number Expected average output per cast after Multicraft.
---@field resourcefulnessChance number Recipe-specific Resourcefulness proc chance from `0` to `1`.
---@field multicraftChance number Recipe-specific Multicraft proc chance from `0` to `1`.
---@field expectedResourcefulnessRefund number Expected fraction of eligible reagent value refunded per cast.
---@field expectedMulticraftYield number Expected extra output as a fraction of base output per cast.
---@field expectedOutputMultiplier number Expected finished-item auction-return multiplier from an applicable Alchemy specialization; `1`, `1.2`, or `1.4`. This does not reduce crafting or material costs.
---@field character string Canonical character identity whose known recipe was used (`name-realm` or Forever's `firstName surname`).
---@field profession string Localized profession name.
---@field stale boolean Whether the character's profession snapshot predates the current game-client build.
---@field spellID integer Recipe spell ID.
---@field outputItemID? integer Crafted item ID; absent for direct enchants.
---@field name string Localized recipe name.
---@field materials YAAHA_API.CraftingMaterial[] Reagent breakdown.

---@alias YAAHA_API.DataUpdatedCallback fun(event: YAAHA_API.DataUpdateEvent, auctionHouseType: YAAHA_API.AuctionHouseType, source: YAAHA_API.DataUpdateSource)

-- YAAHA's public API is a normal global table rather than a LibStub library.
-- Keep the surface deliberately small: functions are added only when their
-- backing data and return contracts are ready for other addons to depend upon.
---@class YAAHA_API
---@field version integer Public API version.
---@field GetVersion fun(): integer
---@field GetItemData fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): YAAHA_API.ItemData?
---@field IterateAuctionHouse fun(auctionHouseType?: YAAHA_API.AuctionHouseType): YAAHA_API.AuctionHouseIterator?
---@field GetAuctionCount fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?
---@field GetAuctionQuantity fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?
---@field GetMinBid fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?
---@field GetMinBuyout fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?
---@field GetFirstNonZeroMarketValue fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?, YAAHA_API.MarketValueSource?
---@field GetCurrentMarketValue fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?
---@field GetMidweekMarketValue fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?
---@field GetWeeklyMarketValue fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?
---@field GetBiweeklyMarketValue fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?
---@field GetMonthlyMarketValue fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?
---@field GetBimonthlyMarketValue fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?
---@field GetLastScanTime fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?
---@field GetAuctionHouseStats fun(auctionHouseType?: YAAHA_API.AuctionHouseType): YAAHA_API.AuctionHouseStats?
---@field GetRealmRollingSaleRate fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): number?
---@field GetRealmRollingSalesPerDay fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): number?
---@field GetRealmRollingAverageSaleValue fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?
---@field IsBreakable fun(itemID: integer): boolean
---@field GetBreakdownResults fun(itemID: integer): YAAHA_API.BreakdownResults?
---@field GetBreakdownValue fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType, fullResults?: boolean): integer|YAAHA_API.PricedBreakdownResults|nil
---@field GetCraftingValue fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType, fullResults?: boolean, currentCharacterOnly?: boolean): integer|YAAHA_API.CraftingResult|nil
---@field GetRecipeCraftingValue fun(spellID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType, fullResults?: boolean, currentCharacterOnly?: boolean): integer|YAAHA_API.CraftingResult|nil
---@field GetPriceSourceValue fun(priceSource: YAAHA_API.PriceSource, itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): integer?, string?
---@field IsPriceSourceValid fun(priceSource: YAAHA_API.PriceSource, itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType): boolean, string?
---@field GetPriceSourceDescription fun(priceSource: YAAHA_API.PriceSource): string?, string?
---@field RegisterCallback fun(receiver: any, event: YAAHA_API.DataUpdateEvent, method?: string|YAAHA_API.DataUpdatedCallback, arg?: any)
---@field UnregisterCallback fun(receiver: any, event: YAAHA_API.DataUpdateEvent)
---@field UnregisterAllCallbacks fun(receiver: any)
local API = {
	version = API_VERSION,
}
---@type YAAHA_API
---@diagnostic disable-next-line: create-global
YAAHA_API = API

local callbackRegistry = LibStub("CallbackHandler-1.0"):New(API)

-- Data producers call this only after committing a complete update. Consumers
-- can therefore query the public API immediately from inside their callback.
function addon:FireAPIEvent(event, ...)
	callbackRegistry:Fire(event, ...)
end

---@return integer version
function API.GetVersion()
	return API_VERSION
end

local copperFields = {
	"minBid",
	"minBuyout",
	"currentMarketValue",
}

local function ResolveAuctionHouseType(auctionHouseType)
	-- Cross-client consumers may pass a faction label unconditionally. Shared-house
	-- clients accept those known labels but normalize all of them to their one market;
	-- unknown strings fail closed on every client.
	if usesSharedAuctionHouse then
		if auctionHouseType == nil or auctionHouseType == "Alliance"
			or auctionHouseType == "Horde" or auctionHouseType == "Neutral"
			or auctionHouseType == "Shared" then
			return "Shared"
		end
		return
	end
	auctionHouseType = auctionHouseType or addon.playerFaction
	if auctionHouseType == "Alliance" or auctionHouseType == "Horde"
		or auctionHouseType == "Neutral" then
		return auctionHouseType
	end
end

local function GetAuctionScope(auctionHouseType)
	auctionHouseType = ResolveAuctionHouseType(auctionHouseType)
	if auctionHouseType == "Shared" then
		return "realm"
	end
	if auctionHouseType == "Neutral" then
		return "realm"
	end
	if auctionHouseType == addon.playerFaction then
		return "factionrealm"
	end
	if auctionHouseType == "Alliance" or auctionHouseType == "Horde" then
		return "opposite"
	end
end

local function GetAuctionContext(auctionHouseType)
	local scope = GetAuctionScope(auctionHouseType)
	-- The API global is created while YAAHA loads, before the required companion
	-- necessarily finishes opening its database. Early consumers fail closed.
	if not addon.auctionDB then
		return nil, scope
	end
	if scope == "opposite" then
		auctionDBModule = auctionDBModule or addon:GetModule("AuctionDB")
		return auctionDBModule:GetOppositeFactionData(), "factionrealm"
	end
	return scope and addon.auctionDB[scope] or nil, scope
end

local function GetAuctionDB(auctionHouseType)
	local scopeDB = GetAuctionContext(auctionHouseType)
	return scopeDB and scopeDB.auctionDB
end

local function NormalizeCopper(value)
	if type(value) ~= "number" or value <= 0 then
		return nil
	end

	-- Preserve any real positive value as at least one copper; otherwise use the
	-- conventional half-up rule instead of Lua's platform-dependent formatting.
	return value < 1 and 1 or floor(value + 0.5)
end

local function NormalizeQuantity(value)
	if type(value) ~= "number" or value < 0 then
		return nil
	end

	return floor(value + 0.5)
end

local function NormalizeRate(value)
	if type(value) ~= "number" or value < 0 or value > 1 then
		return nil
	end

	return floor(value * 1000 + 0.5) / 1000
end

local function SortAuctionResults(left, right)
	return left[1] < right[1]
end

local function IsPositiveInteger(value)
	return type(value) == "number" and value > 0 and value == floor(value)
end

local function GetItemSource(itemID, auctionHouseType)
	if not IsPositiveInteger(itemID) then
		return nil
	end

	local auctionDB = GetAuctionDB(auctionHouseType)
	return dataProcessing:GetMarketItem(auctionDB, itemID)
end

local function GetItemValue(itemID, auctionHouseType, field)
	local data = API.GetItemData(itemID, auctionHouseType)
	return data and data[field]
end

local function GetRealmRollingSaleMetrics(itemID, auctionHouseType)
	if not IsPositiveInteger(itemID) then
		return
	end
	auctionHouseType = ResolveAuctionHouseType(auctionHouseType)
	if auctionHouseType then
		return saleCollector:GetRealmRollingSaleMetrics(itemID, auctionHouseType)
	end
end

---@param source table
local function CopyItemData(source)
	-- Copy only the stable, calculated public surface. In particular, consumers
	-- cannot mutate YAAHA's database or inspect its raw observation history.
	local data = {}
	for index = 1, #copperFields do
		local field = copperFields[index]
		data[field] = NormalizeCopper(source[field])
	end
	local rollingValues = dataProcessing:GetRollingMarketValues(source)
	if rollingValues then
		for field, value in pairs(rollingValues) do
			data[field] = NormalizeCopper(value)
		end
	end
	-- This convenience pair follows the same shortest-to-longest fallback used by
	-- YAAHA's internal valuations. Literal minimum bid and buyout are not market values.
	local marketValue, marketSource = addon:GetFirstMarketValue(source)
	data.firstNonZeroMarketValue = NormalizeCopper(marketValue)
	data.firstNonZeroMarketSource = marketSource
	if type(source.auctionQuantity) == "number" and source.auctionQuantity > 0 then
		data.auctionQuantity = NormalizeQuantity(source.auctionQuantity)
	end
	if type(source.auctionCount) == "number" and source.auctionCount > 0 then
		data.auctionCount = NormalizeQuantity(source.auctionCount)
	end
	if type(source.lastScan) == "number" and source.lastScan > 0 then
		data.lastScan = NormalizeQuantity(source.lastScan)
	end
	return next(data) and data or nil
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return YAAHA_API.ItemData? data
function API.GetItemData(itemID, auctionHouseType)
	local source = GetItemSource(itemID, auctionHouseType)
	if not source then
		return nil
	end

	return CopyItemData(source)
end

---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return YAAHA_API.AuctionHouseIterator? iterator
function API.IterateAuctionHouse(auctionHouseType)
	local auctionDB = GetAuctionDB(auctionHouseType)
	if not auctionDB then
		return nil
	end

	-- Snapshot and sort the public results so a consumer cannot mutate YAAHA's
	-- database and receives deterministic traversal even if data updates later.
	local results = {}
	for itemID in pairs(auctionDB) do
		local source = dataProcessing:GetMarketItem(auctionDB, itemID)
		local data = source and CopyItemData(source)
		if data then
			results[#results + 1] = { itemID, data }
		end
	end
	sort(results, SortAuctionResults)

	local index = 0
	return function()
		index = index + 1
		local result = results[index]
		if result then
			return result[1], result[2]
		end
	end
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? minBid
function API.GetMinBid(itemID, auctionHouseType)
	return GetItemValue(itemID, auctionHouseType, "minBid")
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? auctionQuantity
function API.GetAuctionQuantity(itemID, auctionHouseType)
	return GetItemValue(itemID, auctionHouseType, "auctionQuantity")
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? auctionCount
function API.GetAuctionCount(itemID, auctionHouseType)
	return GetItemValue(itemID, auctionHouseType, "auctionCount")
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? minBuyout
function API.GetMinBuyout(itemID, auctionHouseType)
	return GetItemValue(itemID, auctionHouseType, "minBuyout")
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? firstNonZeroMarketValue
---@return YAAHA_API.MarketValueSource? firstNonZeroMarketSource
function API.GetFirstNonZeroMarketValue(itemID, auctionHouseType)
	local data = API.GetItemData(itemID, auctionHouseType)
	if data then
		return data.firstNonZeroMarketValue, data.firstNonZeroMarketSource
	end
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? currentMarketValue
function API.GetCurrentMarketValue(itemID, auctionHouseType)
	return GetItemValue(itemID, auctionHouseType, "currentMarketValue")
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? midweekMarketValue
function API.GetMidweekMarketValue(itemID, auctionHouseType)
	return GetItemValue(itemID, auctionHouseType, "midweekMarketValue")
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? weeklyMarketValue
function API.GetWeeklyMarketValue(itemID, auctionHouseType)
	return GetItemValue(itemID, auctionHouseType, "weeklyMarketValue")
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? biweeklyMarketValue
function API.GetBiweeklyMarketValue(itemID, auctionHouseType)
	return GetItemValue(itemID, auctionHouseType, "biweeklyMarketValue")
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? monthlyMarketValue
function API.GetMonthlyMarketValue(itemID, auctionHouseType)
	return GetItemValue(itemID, auctionHouseType, "monthlyMarketValue")
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? bimonthlyMarketValue
function API.GetBimonthlyMarketValue(itemID, auctionHouseType)
	return GetItemValue(itemID, auctionHouseType, "bimonthlyMarketValue")
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? lastScan
function API.GetLastScanTime(itemID, auctionHouseType)
	return GetItemValue(itemID, auctionHouseType, "lastScan")
end

---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return YAAHA_API.AuctionHouseStats? stats
function API.GetAuctionHouseStats(auctionHouseType)
	local scopeDB = GetAuctionContext(auctionHouseType)
	local source = scopeDB and scopeDB.auctionStats
	if not source or not dataProcessing:IsRecentMarketTimestamp(source.lastScan)
		or type(source.totalItems) ~= "number" or source.totalItems < 0
		or type(source.totalListings) ~= "number" or source.totalListings < 0 then
		return nil
	end

	return {
		lastScan = floor(source.lastScan + 0.5),
		totalItems = floor(source.totalItems + 0.5),
		totalListings = floor(source.totalListings + 0.5),
	}
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return number? realmRollingSaleRate
function API.GetRealmRollingSaleRate(itemID, auctionHouseType)
	local rate = GetRealmRollingSaleMetrics(itemID, auctionHouseType)
	return NormalizeRate(rate)
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return number? realmRollingSalesPerDay
function API.GetRealmRollingSalesPerDay(itemID, auctionHouseType)
	local _, sold = GetRealmRollingSaleMetrics(itemID, auctionHouseType)
	return type(sold) == "number" and sold >= 0 and sold or nil
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? realmRollingAverageSaleValue
function API.GetRealmRollingAverageSaleValue(itemID, auctionHouseType)
	local _, _, value = GetRealmRollingSaleMetrics(itemID, auctionHouseType)
	return NormalizeCopper(value)
end

---@param itemID integer
---@return boolean isBreakable
function API.IsBreakable(itemID)
	if not IsPositiveInteger(itemID) then
		return false
	end
	return breakdownData:IsBreakable(itemID)
end

---@param itemID integer
---@return YAAHA_API.BreakdownResults? results
function API.GetBreakdownResults(itemID)
	if not IsPositiveInteger(itemID) then
		return nil
	end
	local source = breakdownData:GetResults(itemID)
	if not source then
		return nil
	end
	local data = {
		breakdownType = source.breakdownType,
		requiredQuantity = source.requiredQuantity,
		requiredSkill = source.requiredSkill,
		sampleCount = source.sampleCount,
		results = {},
	}
	for index = 1, #source.results do
		local result = source.results[index]
		data.results[index] = {
			itemID = result.itemID,
			chance = result.chance,
			minQuantity = result.minQuantity,
			maxQuantity = result.maxQuantity,
			expectedQuantity = result.expectedQuantity,
		}
	end
	return data
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@param fullResults? boolean
---@overload fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType, fullResults?: false): integer?
---@overload fun(itemID: integer, auctionHouseType: YAAHA_API.AuctionHouseType|nil, fullResults: true): YAAHA_API.PricedBreakdownResults?
---@return integer|YAAHA_API.PricedBreakdownResults|nil value
function API.GetBreakdownValue(itemID, auctionHouseType, fullResults)
	if not IsPositiveInteger(itemID) then
		return nil
	end
	if fullResults ~= nil and type(fullResults) ~= "boolean" then
		return nil
	end
	local auctionDB = GetAuctionDB(auctionHouseType)
	if not auctionDB then
		return nil
	end
	local scope = addon.auctionDB and auctionDB == addon.auctionDB.realm.auctionDB
		and "realm" or "factionrealm"
	local data = breakdownData:GetValue(itemID, scope, auctionDB)
	if not data or data.expectedUnitValue == nil then
		return nil
	end
	local expectedValue = NormalizeCopper(data.expectedUnitValue)
	if not fullResults then
		return expectedValue
	end

	local result = {
		expectedValue = expectedValue,
		breakdownType = data.breakdownType,
		requiredQuantity = data.requiredQuantity,
		requiredSkill = data.requiredSkill,
		sampleCount = data.sampleCount,
		results = {},
	}
	for index = 1, #data.results do
		local source = data.results[index]
		result.results[index] = {
			itemID = source.itemID,
			chance = source.chance,
			minQuantity = source.minQuantity,
			maxQuantity = source.maxQuantity,
			expectedQuantity = source.expectedQuantity,
			marketValue = NormalizeCopper(source.marketValue),
			priceSource = source.priceSource,
			expectedValue = NormalizeCopper(source.expectedValue),
			missingPrice = source.missingPrice,
		}
	end
	return result
end

---@param value number
---@return integer copper
local function NormalizeRequiredCopper(value)
	return addon:RoundMoney(value) or 0
end

local CopyCraftingResult
---@return YAAHA_API.CraftingResult? result
function CopyCraftingResult(source)
	-- Partial internal results let the tooltip show known reagent prices beside
	-- unresolved ones, but an incomplete total does not satisfy the public API.
	if not source or not source.value then
		return nil
	end
	---@type YAAHA_API.CraftingResult
	local result = {
		value = NormalizeRequiredCopper(source.value),
		totalReagentValue = NormalizeRequiredCopper(source.totalReagentValue),
		expectedReagentValue = NormalizeRequiredCopper(source.expectedReagentValue),
		resourcefulnessSavings = NormalizeRequiredCopper(source.resourcefulnessSavings),
		outputQuantity = source.outputQuantity,
		effectiveOutputQuantity = source.effectiveOutputQuantity,
		resourcefulnessChance = source.resourcefulnessChance,
		multicraftChance = source.multicraftChance,
		expectedResourcefulnessRefund = source.expectedResourcefulnessRefund,
		expectedMulticraftYield = source.expectedMulticraftYield,
		expectedOutputMultiplier = source.expectedOutputMultiplier,
		character = source.character,
		profession = source.profession,
		stale = source.stale,
		spellID = source.spellID,
		outputItemID = source.outputItemID,
		name = source.name,
		materials = {},
	}
	for index = 1, #source.materials do
		local material = source.materials[index]
		local copy = {
			itemID = material.itemID,
			quantity = material.quantity,
			unitValue = NormalizeRequiredCopper(material.unitValue),
			totalValue = NormalizeRequiredCopper(material.totalValue),
			source = material.source,
			resourcefulnessEligible = material.resourcefulnessEligible,
		}
		if material.source == "convert" and material.detail and material.detail.itemID then
			copy.conversion = {
				itemID = material.detail.itemID,
				quantity = material.detail.quantity,
				priceSource = material.detail.priceSource,
			}
		elseif material.source == "crafting" then
			copy.crafting = CopyCraftingResult(material.detail)
		end
		result.materials[index] = copy
	end
	return result
end

local function ValidateCraftingArguments(id, fullResults, currentCharacterOnly)
	return IsPositiveInteger(id)
		and (fullResults == nil or type(fullResults) == "boolean")
		and (currentCharacterOnly == nil or type(currentCharacterOnly) == "boolean")
end

---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@param fullResults? boolean
---@param currentCharacterOnly? boolean
---@overload fun(itemID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType, fullResults?: false, currentCharacterOnly?: boolean): integer?
---@overload fun(itemID: integer, auctionHouseType: YAAHA_API.AuctionHouseType|nil, fullResults: true, currentCharacterOnly?: boolean): YAAHA_API.CraftingResult?
---@return integer|YAAHA_API.CraftingResult|nil value
function API.GetCraftingValue(itemID, auctionHouseType, fullResults, currentCharacterOnly)
	if not ValidateCraftingArguments(itemID, fullResults, currentCharacterOnly) then
		return nil
	end
	local auctionDB = GetAuctionDB(auctionHouseType)
	local allowAlchemySpecialization = usesSharedAuctionHouse
		or GetAuctionScope(auctionHouseType) == "factionrealm"
	local result = auctionDB and professionScanner:GetItemCrafting(
		itemID, auctionDB, currentCharacterOnly, allowAlchemySpecialization)
	if fullResults then
		return CopyCraftingResult(result)
	end
	return result and result.value and NormalizeRequiredCopper(result.value) or nil
end

---@param spellID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@param fullResults? boolean
---@param currentCharacterOnly? boolean
---@overload fun(spellID: integer, auctionHouseType?: YAAHA_API.AuctionHouseType, fullResults?: false, currentCharacterOnly?: boolean): integer?
---@overload fun(spellID: integer, auctionHouseType: YAAHA_API.AuctionHouseType|nil, fullResults: true, currentCharacterOnly?: boolean): YAAHA_API.CraftingResult?
---@return integer|YAAHA_API.CraftingResult|nil value
function API.GetRecipeCraftingValue(spellID, auctionHouseType, fullResults, currentCharacterOnly)
	if not ValidateCraftingArguments(spellID, fullResults, currentCharacterOnly) then
		return nil
	end
	local auctionDB = GetAuctionDB(auctionHouseType)
	local allowAlchemySpecialization = usesSharedAuctionHouse
		or GetAuctionScope(auctionHouseType) == "factionrealm"
	local result = auctionDB and professionScanner:GetRecipeCrafting(
		spellID, auctionDB, currentCharacterOnly, allowAlchemySpecialization)
	if fullResults then
		return CopyCraftingResult(result)
	end
	return result and result.value and NormalizeRequiredCopper(result.value) or nil
end

local function GetReagentCost(itemID, auctionHouseType)
	if not professionScanner:IsKnownReagent(itemID) then
		return
	end
	local auctionDB = GetAuctionDB(auctionHouseType)
	if not auctionDB then
		return
	end
	local allowAlchemySpecialization = usesSharedAuctionHouse
		or GetAuctionScope(auctionHouseType) == "factionrealm"
	local result = professionScanner:GetMaterialCost(
		itemID, auctionDB, false, allowAlchemySpecialization)
	return result and result.value and NormalizeRequiredCopper(result.value) or nil
end

local priceSourceDefinitions = {
	minBid = {
		label = "Minimum bid",
		getValue = API.GetMinBid,
	},
	minBuyout = {
		label = "Minimum buyout",
		getValue = API.GetMinBuyout,
	},
	currentMarketValue = {
		label = "Current market value",
		getValue = API.GetCurrentMarketValue,
	},
	midweekMarketValue = {
		label = "3-day market value",
		getValue = API.GetMidweekMarketValue,
	},
	weeklyMarketValue = {
		label = "7-day market value",
		getValue = API.GetWeeklyMarketValue,
	},
	biweeklyMarketValue = {
		label = "14-day market value",
		getValue = API.GetBiweeklyMarketValue,
	},
	monthlyMarketValue = {
		label = "30-day market value",
		getValue = API.GetMonthlyMarketValue,
	},
	bimonthlyMarketValue = {
		label = "60-day market value",
		getValue = API.GetBimonthlyMarketValue,
	},
	crafting = {
		label = "Crafting cost",
		getValue = API.GetCraftingValue,
	},
	reagentCost = {
		label = "Reagent cost",
		getValue = GetReagentCost,
	},
	breakdown = {
		label = "Expected breakdown value",
		getValue = API.GetBreakdownValue,
	},
}

local function GetPriceSourceDefinition(priceSource)
	if type(priceSource) ~= "string" then
		return nil, "priceSource must be a string"
	end
	local definition = priceSourceDefinitions[priceSource]
	if not definition then
		return nil, "Unknown YAAHA price source: " .. tostring(priceSource)
	end
	return definition
end

---@param priceSource YAAHA_API.PriceSource
---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return integer? value
---@return string? errorMessage
function API.GetPriceSourceValue(priceSource, itemID, auctionHouseType)
	local definition, errorMessage = GetPriceSourceDefinition(priceSource)
	if not definition then
		return nil, errorMessage
	end
	if not IsPositiveInteger(itemID) then
		return nil, "itemID must be a positive integer"
	end
	local value = definition.getValue(itemID, auctionHouseType)
	if type(value) ~= "number" or value <= 0 then
		return nil, format("YAAHA price source '%s' did not resolve for item %d", priceSource, itemID)
	end
	return value
end

---@param priceSource YAAHA_API.PriceSource
---@param itemID integer
---@param auctionHouseType? YAAHA_API.AuctionHouseType
---@return boolean isValid
---@return string? errorMessage
function API.IsPriceSourceValid(priceSource, itemID, auctionHouseType)
	local value, errorMessage = API.GetPriceSourceValue(priceSource, itemID, auctionHouseType)
	return value ~= nil, errorMessage
end

---@param priceSource YAAHA_API.PriceSource
---@return string? description
---@return string? errorMessage
function API.GetPriceSourceDescription(priceSource)
	local definition, errorMessage = GetPriceSourceDefinition(priceSource)
	if not definition then
		return nil, errorMessage
	end
	return "YAAHA " .. L[definition.label]
end