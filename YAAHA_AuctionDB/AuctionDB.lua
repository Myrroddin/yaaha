-- Owns, restores, compresses, and saves YAAHA's canonical auction databases.

local C_EncodingUtil = C_EncodingUtil
local FACTION_NEUTRAL = FACTION_NEUTRAL
local format = string.format
local GetNormalizedRealmName = GetNormalizedRealmName
local GetServerTime = GetServerTime
local LibStub = LibStub
local next = next
local pairs = pairs
local pcall = pcall
local rawset = rawset
local sort = table.sort
local stringSub = string.sub
local type = type

local addon = LibStub("AceAddon-3.0"):GetAddon("YAAHA")
local module = addon:NewModule("AuctionDB", "AceEvent-3.0")
local usesSharedAuctionHouse = addon.usesSharedAuctionHouse
local dataProcessing = addon:GetModule("DataProcessing")
local saleCollector = addon:GetModule("SaleCollector")
local L = LibStub("AceLocale-3.0"):GetLocale("YAAHA")

local BASE64_VARIANT = addon.base64Variant
local COMPRESSION_METHOD = addon.compressionMethod
local FORMAT_VERSION = 1
local defaults = {
	factionrealm = {
		auctionDB = {},
		compressedAuctionDB = nil,
		auctionStats = {},
	},
	realm = {
		auctionDB = {},
		compressedAuctionDB = nil,
		auctionStats = {},
	},
}
local oppositeFactionData
local oppositeFactionKey
local oppositeFactionLoaded = false
local previousPayloads = {}
local restoreFailed = {}
local startupPrunedRecords = 0
local startupReported = false
local SCOPES = { "factionrealm", "realm" }
local DEAL_CACHE_FIELDS = { "vendorList", "disenchantList", "millingList", "prospectList" }

local function SortByLastScan(left, right)
	return left.lastScan > right.lastScan
end

local function InitializeFactionScope(scopeDB)
	scopeDB.auctionDB = scopeDB.auctionDB or {}
	scopeDB.auctionStats = scopeDB.auctionStats or {}
	return scopeDB
end

local function ScopeName(scope)
	return usesSharedAuctionHouse and L["Shared"]
		or scope == "realm" and FACTION_NEUTRAL
		or addon.localizedPlayerFaction or addon.playerFaction
end

local function EncodeAuctionDB(auctionDB)
	local succeeded, serialized = pcall(addon.Serialize, addon, auctionDB)
	if not succeeded or type(serialized) ~= "string" then
		return
	end

	succeeded, serialized = pcall(C_EncodingUtil.CompressString, serialized, COMPRESSION_METHOD)
	if not succeeded or type(serialized) ~= "string" then
		return
	end

	succeeded, serialized = pcall(C_EncodingUtil.EncodeBase64, serialized, BASE64_VARIANT)
	if succeeded and type(serialized) == "string" then
		return serialized
	end
end

local function DecodeAuctionDB(payload)
	if type(payload) ~= "string" then
		return
	end

	local succeeded, decoded = pcall(C_EncodingUtil.DecodeBase64, payload, BASE64_VARIANT)
	if not succeeded or type(decoded) ~= "string" then
		return
	end

	succeeded, decoded = pcall(C_EncodingUtil.DecompressString, decoded, COMPRESSION_METHOD)
	if not succeeded or type(decoded) ~= "string" then
		return
	end

	local called, deserialized, auctionDB = pcall(addon.Deserialize, addon, decoded)
	if called and deserialized and type(auctionDB) == "table" then
		return auctionDB
	end
end

local function DecodeStoredAuctionDB(stored)
	if type(stored) ~= "table" or stored.version ~= FORMAT_VERSION then
		return
	end
	local auctionDB = DecodeAuctionDB(stored.payload)
	if auctionDB then
		return auctionDB, stored.payload
	end
	auctionDB = DecodeAuctionDB(stored.backupPayload)
	return auctionDB, auctionDB and stored.backupPayload or nil
end

local function LoadOppositeFactionData()
	oppositeFactionLoaded = true
	oppositeFactionData = nil
	if usesSharedAuctionHouse or not addon.oppositeFaction then
		return
	end

	-- AceDB exposes only the active faction-realm directly. Read AuctionDB's raw
	-- scopes to find the freshest opposite-faction database in the realm group.
	local prefix = addon.oppositeFaction .. " - "
	local candidates = {}
	for key, scopeDB in pairs(module.db.sv.factionrealm or {}) do
		if stringSub(key, 1, #prefix) == prefix then
			local realm = stringSub(key, #prefix + 1)
			if addon:IsConnectedRealm(realm) then
				candidates[#candidates + 1] = {
					db = scopeDB,
					key = key,
					lastScan = scopeDB.auctionStats and scopeDB.auctionStats.lastScan or 0,
				}
			end
		end
	end
	sort(candidates, SortByLastScan)

	for index = 1, #candidates do
		local scopeDB = candidates[index].db
		local auctionDB, restoredPayload
		if type(scopeDB.auctionDB) == "table" then
			auctionDB = scopeDB.auctionDB
		else
			auctionDB, restoredPayload = DecodeStoredAuctionDB(scopeDB.compressedAuctionDB)
		end
		if auctionDB and (next(auctionDB)
			or scopeDB.auctionStats and scopeDB.auctionStats.lastScan) then
			oppositeFactionKey = candidates[index].key
			oppositeFactionData = InitializeFactionScope(scopeDB)
			oppositeFactionData.auctionDB = auctionDB
			if scopeDB.compressedAuctionDB then
				previousPayloads[oppositeFactionKey] = restoredPayload
				scopeDB.compressedAuctionDB = nil
			end
			return
		end
	end
end

local function CreateOppositeFactionData()
	local realm = GetNormalizedRealmName()
	if not realm or not addon.oppositeFaction then
		return
	end
	oppositeFactionKey = addon.oppositeFaction .. " - " .. realm
	local scopes = module.db.sv.factionrealm
	scopes[oppositeFactionKey] = scopes[oppositeFactionKey] or {}
	oppositeFactionData = InitializeFactionScope(scopes[oppositeFactionKey])
	return oppositeFactionData
end

local function RestoreScope(scope)
	local scopeDB = module.db[scope]
	local stored = scopeDB.compressedAuctionDB
	if stored == nil then
		return
	end
	if type(stored) ~= "table" or stored.version ~= FORMAT_VERSION then
		restoreFailed[scope] = true
		addon:Print(format(
			L["YAAHA could not restore the %s auction database. Its compressed data was preserved."],
			ScopeName(scope)))
		return
	end

	local auctionDB = DecodeAuctionDB(stored.payload)
	local restoredPayload = stored.payload
	if not auctionDB and stored.backupPayload then
		auctionDB = DecodeAuctionDB(stored.backupPayload)
		restoredPayload = stored.backupPayload
		if auctionDB then
			addon:Print(format(L["YAAHA restored the previous copy of the %s auction database."],
				ScopeName(scope)))
		end
	end

	if not auctionDB then
		restoreFailed[scope] = true
		addon:Print(format(
			L["YAAHA could not restore the %s auction database. Its compressed data was preserved."],
			ScopeName(scope)))
		return
	end

	-- Retain the preceding valid payload in memory so the next save can keep one
	-- recoverable generation without a second decompressed database in memory.
	previousPayloads[scope] = restoredPayload
	scopeDB.auctionDB = auctionDB
	scopeDB.compressedAuctionDB = nil
end

local function StoreScope(scope)
	local scopeDB = module.db[scope]
	if restoreFailed[scope] then
		-- Never replace unreadable bytes with an empty default; a later fix or manual
		-- recovery may still be able to restore the original compressed payload.
		return
	end

	local auctionDB = scopeDB.auctionDB
	if type(auctionDB) ~= "table" or not next(auctionDB) then
		scopeDB.compressedAuctionDB = nil
		return
	end

	local payload = EncodeAuctionDB(auctionDB)
	if not payload then
		-- Compression is transactional. If encoding fails, Blizzard's ordinary
		-- SavedVariables writer still receives the decompressed table.
		return
	end

	scopeDB.compressedAuctionDB = {
		version = FORMAT_VERSION,
		payload = payload,
		backupPayload = previousPayloads[scope],
	}
	scopeDB.auctionDB = nil
end

local function PruneDealCache(scopeDB, lastScan, now)
	if not dataProcessing:IsExpiredMarketTimestamp(scopeDB.dealCacheLastScan or lastScan, now) then
		return
	end
	scopeDB.dealCacheLastScan = nil
	for index = 1, #DEAL_CACHE_FIELDS do
		scopeDB[DEAL_CACHE_FIELDS[index]] = nil
	end
end

local function PruneSavedPayload(payload, now, today)
	local auctionDB = DecodeAuctionDB(payload)
	if not auctionDB then
		return payload, nil, 0
	end
	local changed, removed = dataProcessing:PruneMarketScope({ auctionDB = auctionDB }, now, today)
	if not next(auctionDB) then
		return nil, auctionDB, removed
	end
	if changed then
		-- If recompression fails, keep the recoverable payload. A later load
		-- will still prune the decoded records before exposing them.
		local updated = EncodeAuctionDB(auctionDB)
		if not updated then
			return payload, auctionDB, 0
		end
		payload = updated
	end
	return payload, auctionDB, removed
end

local function PruneSavedScope(scopeDB, now, today)
	local stored = scopeDB.compressedAuctionDB
	if type(stored) ~= "table" or stored.version ~= FORMAT_VERSION then
		local data = { auctionDB = scopeDB.auctionDB or {}, auctionStats = scopeDB.auctionStats }
		local _, removed = dataProcessing:PruneMarketScope(data, now, today)
		scopeDB.auctionStats = data.auctionStats
		return removed
	end

	local payload, auctionDB, removed = PruneSavedPayload(stored.payload, now, today)
	local backupPayload, backupDB, backupRemoved = PruneSavedPayload(stored.backupPayload, now, today)
	if not auctionDB and not backupDB then
		return 0
	end

	local data = { auctionDB = {}, auctionStats = scopeDB.auctionStats }
	dataProcessing:PruneMarketScope(data, now, today)
	scopeDB.auctionStats = data.auctionStats
	if payload or backupPayload then
		stored.payload, stored.backupPayload = payload or backupPayload, payload and backupPayload or nil
	else
		scopeDB.compressedAuctionDB = nil
	end
	-- The backup is a second copy of the same market history. Count it only
	-- when it is the recoverable copy used for the scope.
	return auctionDB and removed or backupRemoved
end

function module:OnInitialize()
	self.db = LibStub("AceDB-3.0"):New("YAAHA_AuctionDBDB", defaults, true)
	addon.auctionDB = self.db
	local now = GetServerTime()
	local today = addon:GetServerDay(now)
	for index = 1, #SCOPES do
		local scope = SCOPES[index]
		local scopeDB = self.db[scope]
		PruneDealCache(addon.db[scope], scopeDB.auctionStats.lastScan, now)
		RestoreScope(scope)
		local changed, removed = dataProcessing:PruneMarketScope(scopeDB, now, today)
		startupPrunedRecords = startupPrunedRecords + removed
		if changed then
			local payload, decoded = PruneSavedPayload(previousPayloads[scope], now, today)
			previousPayloads[scope] = decoded and payload or nil
		end
		local savedScopes = self.db.sv[scope] or {}
		local savedDealScopes = addon.db.sv[scope] or {}
		for key, savedScope in pairs(savedDealScopes) do
			if key ~= self.db.keys[scope] then
				local stats = savedScopes[key] and savedScopes[key].auctionStats
				PruneDealCache(savedScope, stats and stats.lastScan, now)
			end
		end
		for key, savedScope in pairs(savedScopes) do
			if key ~= self.db.keys[scope] then
				startupPrunedRecords = startupPrunedRecords + PruneSavedScope(savedScope, now, today)
			end
		end
	end
end

function module:OnEnable()
	LoadOppositeFactionData()
	self:RegisterEvent("PLAYER_LOGOUT")
	if startupReported then
		return
	end
	startupReported = true

	local removed = startupPrunedRecords + saleCollector:GetStartupPrunedRecords()
	if removed > 0 and addon.db.profile.showPruningMessage then
		addon:Printf(L["Pruned records: %d"], removed)
	end
	local activeMarket = self.db.factionrealm
	if (addon.playerFaction == "Alliance" or addon.playerFaction == "Horde")
		and not restoreFailed.factionrealm and not next(activeMarket.auctionDB)
		and not dataProcessing:IsRecentMarketTimestamp(activeMarket.auctionStats.lastScan) then
		addon:Print(L["No auction data. Scan the auction house to get started."])
	end
end

function module:GetOppositeFactionData()
	if not oppositeFactionLoaded then
		LoadOppositeFactionData()
	end
	return oppositeFactionData, addon.oppositeFactionName
end

function module:GetOrCreateOppositeFactionData()
	if not oppositeFactionLoaded then
		LoadOppositeFactionData()
	end
	return oppositeFactionData or CreateOppositeFactionData(), addon.oppositeFactionName
end

function module:RefreshFactionScope(previousFactionrealmKey, factionrealmKey)
	local db = self.db
	if not db or db.keys.factionrealm == factionrealmKey then
		return
	end
	local factionrealmregionKey = db.keys.factionrealmregion
	db.keys.faction = addon.playerFaction
	db.keys.factionrealm = factionrealmKey
	if factionrealmregionKey then
		db.keys.factionrealmregion = factionrealmKey
			.. factionrealmregionKey:sub(#previousFactionrealmKey + 1)
	end
	rawset(db, "faction", nil)
	rawset(db, "factionrealm", nil)
	rawset(db, "factionrealmregion", nil)
	oppositeFactionLoaded = false
	LoadOppositeFactionData()
end

function module:PLAYER_LOGOUT()
	for index = 1, #SCOPES do
		StoreScope(SCOPES[index])
	end
	if oppositeFactionData then
		local auctionDB = oppositeFactionData.auctionDB
		local payload = type(auctionDB) == "table" and next(auctionDB)
			and EncodeAuctionDB(auctionDB) or nil
		if payload and oppositeFactionKey then
			oppositeFactionData.compressedAuctionDB = {
				version = FORMAT_VERSION,
				payload = payload,
				backupPayload = previousPayloads[oppositeFactionKey],
			}
			oppositeFactionData.auctionDB = nil
		end
	end
end