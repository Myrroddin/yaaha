-- Collects known recipes from the legacy Craft and TradeSkill profession APIs.

local C_Item = C_Item
local C_Spell = C_Spell
local C_Timer = C_Timer
local CollapseCraftSkillLine = CollapseCraftSkillLine
local CollapseSkillHeader = CollapseSkillHeader
local CollapseTradeSkillSubClass = CollapseTradeSkillSubClass
local ExpandCraftSkillLine = ExpandCraftSkillLine
local ExpandSkillHeader = ExpandSkillHeader
local ExpandTradeSkillSubClass = ExpandTradeSkillSubClass
local GetCraftDisplaySkillLine = GetCraftDisplaySkillLine
local GetCraftInfo = GetCraftInfo
local GetCraftItemLink = GetCraftItemLink
local GetCraftNumReagents = GetCraftNumReagents
local GetCraftReagentInfo = GetCraftReagentInfo
local GetCraftReagentItemLink = GetCraftReagentItemLink
local GetCraftRecipeLink = GetCraftRecipeLink
local GetNumCrafts = GetNumCrafts
local GetNumSkillLines = GetNumSkillLines
local GetNumTradeSkills = GetNumTradeSkills
local GetProfessionInfo = GetProfessionInfo
local GetProfessions = GetProfessions
local GetSkillLineInfo = GetSkillLineInfo
local GetTime = GetTime
local GetTradeSkillInfo = GetTradeSkillInfo
local GetTradeSkillItemLink = GetTradeSkillItemLink
local GetTradeSkillLine = GetTradeSkillLine
local GetTradeSkillNumMade = GetTradeSkillNumMade
local GetTradeSkillNumReagents = GetTradeSkillNumReagents
local GetTradeSkillReagentInfo = GetTradeSkillReagentInfo
local GetTradeSkillReagentItemLink = GetTradeSkillReagentItemLink
local GetTradeSkillRecipeLink = GetTradeSkillRecipeLink
local IsTradeSkillLinked = IsTradeSkillLinked
local LibStub = LibStub
local match = string.match
local next = next
local tonumber = tonumber
local UNKNOWN = UNKNOWN

local MINING_SPELL_ID = 2575
local SMELTING_SPELL_ID = 2656
local PRIMARY_PROFESSION_SLOT_COUNT = 2
local PROFESSION_SLOT_COUNT = 5

local addon = LibStub("AceAddon-3.0"):GetAddon("YAAHA")
local ALCHEMY_SKILL_LINE = addon.alchemySkillLineID
local module = addon:GetModule("ProfessionScanner")
local enchantingCraftData = addon:GetModule("EnchantingCraftData")
-- Wrath and Mists map direct enchant spells to auctionable scroll items.
local enchantingScrollData = addon:GetModule("EnchantingScrollData", true)

local craftScanPending = false
local scanningCraft = false
local scanningTradeSkill = false
local tradeSkillScanPending = false
local ignoreCraftUpdatesUntil = 0
local ignoreTradeSkillUpdatesUntil = 0
local craftScanAttempt = 1
local tradeSkillScanAttempt = 1
local professionSlots = {}
local professionReconcilePending = false
local professionReconcileAttempt = 1
local professionReconcileAllowEmpty = false

local function GetSpellName(spellID)
	local info = C_Spell.GetSpellInfo(spellID)
	return info and info.name
end

local MINING_NAME = GetSpellName(MINING_SPELL_ID)
local SMELTING_NAME = GetSpellName(SMELTING_SPELL_ID)

local function GetSpellID(link)
	local spellID = link and (match(link, "enchant:(%d+)") or match(link, "spell:(%d+)"))
	return spellID and tonumber(spellID)
end

local function GetCraftOutputItemID(name, outputLink, spellID)
	local itemID = spellID and enchantingCraftData:GetCraftedItem(spellID)
	if itemID then
		return itemID
	end
	itemID = addon:GetItemID(outputLink)
	if itemID then
		return itemID
	end
	-- Classic Enchanting returns enchant links for item-producing oils, wands,
	-- and rods. A same-named item resolves those while direct enchants remain nil.
	return C_Item.GetItemInfoInstant(name)
end

local function ReadSkillLines()
	local count = GetNumSkillLines()
	if not count or count <= 0 then
		return
	end
	local collapsedHeaders = {}
	for index = 1, count do
		local skillName, isHeader, isExpanded = GetSkillLineInfo(index)
		if skillName and isHeader and not isExpanded then
			collapsedHeaders[skillName] = true
		end
	end
	if next(collapsedHeaders) then
		ExpandSkillHeader(0)
		count = GetNumSkillLines()
	end
	local skillLines = {}
	for index = 1, count do
		local skillName, isHeader = GetSkillLineInfo(index)
		if skillName and not isHeader then
			skillLines[skillName] = true
		end
	end
	if next(collapsedHeaders) then
		for index = GetNumSkillLines(), 1, -1 do
			local skillName, isHeader = GetSkillLineInfo(index)
			if isHeader and collapsedHeaders[skillName] then
				CollapseSkillHeader(index)
			end
		end
	end
	return next(skillLines) and skillLines or nil
end

local function ResolveSkillLineName(name, skillLines)
	if skillLines[name] then
		return name
	end
	if name == SMELTING_NAME and MINING_NAME and skillLines[MINING_NAME] then
		return MINING_NAME
	end
end

local function GetProfessionIdentity(name)
	professionSlots[1], professionSlots[2], professionSlots[3],
		professionSlots[4], professionSlots[5] = GetProfessions()
	local primary1, primary2 = professionSlots[1], professionSlots[2]
	for slot = 1, PROFESSION_SLOT_COUNT do
		local professionIndex = professionSlots[slot]
		if professionIndex then
			local professionName, _, _, _, _, _, skillLineID =
				GetProfessionInfo(professionIndex)
			if professionName == name or name == SMELTING_NAME and professionName == MINING_NAME then
				return skillLineID, professionIndex == primary1 or professionIndex == primary2
			end
		end
	end
end

local function ReadPrimaryProfessions(allowEmpty)
	professionSlots[1], professionSlots[2], professionSlots[3],
		professionSlots[4], professionSlots[5] = GetProfessions()
	local primaryProfessions = {
		ids = {},
		names = {},
	}
	local hasProfession = false
	for slot = 1, PRIMARY_PROFESSION_SLOT_COUNT do
		local professionIndex = professionSlots[slot]
		if professionIndex then
			local professionName, _, _, _, _, _, skillLineID =
				GetProfessionInfo(professionIndex)
			-- A populated slot without its details means Blizzard is still
			-- rebuilding profession data. Never prune from an incomplete snapshot.
			if not professionName then
				return
			end
			hasProfession = true
			primaryProfessions.names[professionName] = true
			if skillLineID then
				primaryProfessions.ids[skillLineID] = true
			end
		end
	end
	if not hasProfession and not allowEmpty then
		return
	end
	return primaryProfessions
end

local function ShouldRemoveProfession(_, profession, primaryProfessions)
	if (profession.collector and profession.collector ~= "classic")
		or profession.isPrimary ~= true then
		return false
	end
	local knownByID = profession.skillLineID
		and primaryProfessions.ids[profession.skillLineID]
	local knownByName = profession.skillLineName
		and primaryProfessions.names[profession.skillLineName]
	return not knownByID and not knownByName
end

local function ReconcileProfessions(allowEmpty)
	local primaryProfessions = ReadPrimaryProfessions(allowEmpty)
	if not primaryProfessions then
		return false
	end
	-- Secondary professions are permanent once learned. Only forgotten primary
	-- professions invalidate their saved recipes and reagent indexes.
	module:RemoveProfessions(ShouldRemoveProfession, primaryProfessions)
	return true
end

local RunProfessionReconcile

local function QueueProfessionReconcile(allowEmpty)
	professionReconcileAllowEmpty = professionReconcileAllowEmpty or allowEmpty
	professionReconcileAttempt = 1
	if professionReconcilePending then
		return
	end
	professionReconcilePending = true
	C_Timer.After(0, RunProfessionReconcile)
end

RunProfessionReconcile = function()
	professionReconcilePending = false
	if ReconcileProfessions(professionReconcileAllowEmpty) then
		professionReconcileAllowEmpty = false
		return
	end
	if professionReconcileAttempt < 10 then
		-- TSM likewise retries while Blizzard is still populating profession info.
		professionReconcileAttempt = professionReconcileAttempt + 1
		professionReconcilePending = true
		C_Timer.After(0.1, RunProfessionReconcile)
	else
		professionReconcileAllowEmpty = false
	end
end

local function ReadReagents(index, isCraft)
	local reagents = {}
	local count = isCraft and GetCraftNumReagents(index) or GetTradeSkillNumReagents(index)
	if count == nil then
		return nil, false
	end
	for reagentIndex = 1, count do
		local link = isCraft and GetCraftReagentItemLink(index, reagentIndex)
			or GetTradeSkillReagentItemLink(index, reagentIndex)
		local itemID = addon:GetItemID(link)
		local quantity
		if isCraft then
			local _, _, reagentQuantity = GetCraftReagentInfo(index, reagentIndex)
			quantity = reagentQuantity
		else
			local _, _, reagentQuantity = GetTradeSkillReagentInfo(index, reagentIndex)
			quantity = reagentQuantity
		end
		if not itemID or not quantity or quantity <= 0 then
			return nil, false
		end
		reagents[itemID] = (reagents[itemID] or 0) + quantity
	end
	return reagents, true
end

local function ReadRecipe(index, name, isCraft, altVerb, isAlchemy)
	local recipeLink = isCraft and GetCraftRecipeLink(index) or GetTradeSkillRecipeLink(index)
	local outputLink = isCraft and GetCraftItemLink(index) or GetTradeSkillItemLink(index)
	local spellID = GetSpellID(recipeLink) or GetSpellID(outputLink)
	local isEnchant = match(outputLink or recipeLink or "", "enchant:") ~= nil
	local outputItemID = isCraft and GetCraftOutputItemID(name, outputLink, spellID)
		or addon:GetItemID(outputLink)
	if isEnchant and enchantingScrollData and spellID and not outputItemID then
		outputItemID = enchantingScrollData:GetEnchant(spellID)
	end
	local alchemyCategory, expansionID
	if isAlchemy then
		local ready
		alchemyCategory, expansionID, ready = module:GetAlchemyRecipeData(
			outputItemID, altVerb ~= nil and altVerb ~= "")
		if not ready then
			return nil, nil, false
		end
	end
	local minMade, maxMade
	if isCraft then
		minMade, maxMade = 1, 1
	else
		minMade, maxMade = GetTradeSkillNumMade(index)
	end
	minMade = minMade and minMade > 0 and minMade or 1
	maxMade = maxMade and maxMade > 0 and maxMade or minMade
	local reagents, complete = ReadReagents(index, isCraft)
	if not complete then
		return nil, nil, false
	end
	local recipeKey = spellID or "recipe:" .. name
	return recipeKey, {
		name = name,
		spellID = spellID,
		outputItemID = outputItemID,
		isEnchant = isEnchant,
		alchemyCategory = alchemyCategory,
		expansionID = expansionID,
		minMade = minMade,
		maxMade = maxMade,
		reagents = reagents,
	}, true
end

local function IsLinkedProfession()
	if not IsTradeSkillLinked then
		return false
	end
	local linked, owner = IsTradeSkillLinked()
	return linked or owner and owner ~= ""
end

local function SaveProfession(name, currentLevel, maxLevel, recipes)
	if not name or name == "" or name == UNKNOWN then
		return false
	end
	local skillLineID, isPrimary = GetProfessionIdentity(name)
	local skillLines = ReadSkillLines()
	local skillLineName = skillLines and ResolveSkillLineName(name, skillLines)
	return module:SaveProfession(skillLineID or name, {
		collector = "classic",
		name = name,
		skillLineID = skillLineID,
		skillLineName = skillLineName,
		isPrimary = isPrimary,
		alchemyMastery = skillLineID == ALCHEMY_SKILL_LINE
			and module:GetActiveAlchemyMastery() or nil,
		currentLevel = currentLevel,
		maxLevel = maxLevel,
		recipes = recipes,
	})
end

local function RestoreTradeSkillHeaders(collapsedHeaders)
	for index = GetNumTradeSkills(), 1, -1 do
		local headerName, headerType = GetTradeSkillInfo(index)
		if headerType == "header" and collapsedHeaders[headerName] then
			CollapseTradeSkillSubClass(index)
		end
	end
end

local function ScanTradeSkill()
	if scanningTradeSkill or IsLinkedProfession() then
		return true
	end
	local name, currentLevel, maxLevel = GetTradeSkillLine()
	if not name or name == UNKNOWN or not maxLevel or maxLevel == 0 then
		return false
	end
	scanningTradeSkill = true
	local skillLineID = GetProfessionIdentity(name)
	local isAlchemy = skillLineID == ALCHEMY_SKILL_LINE
	-- Hidden recipe rows are absent from the legacy API. Expand every header for a
	-- complete snapshot, then restore precisely the headers the player had collapsed.
	local collapsedHeaders = {}
	for index = 1, GetNumTradeSkills() do
		local headerName, headerType, _, isExpanded = GetTradeSkillInfo(index)
		if headerType == "header" and not isExpanded then
			collapsedHeaders[headerName] = true
		end
	end
	if next(collapsedHeaders) then
		ExpandTradeSkillSubClass(0)
	end
	local recipes = {}
	local complete = true
	local recipeCount = 0
	for index = 1, GetNumTradeSkills() do
		local recipeName, recipeType, _, _, altVerb = GetTradeSkillInfo(index)
		if recipeName and recipeType ~= "header" and recipeType ~= "subheader" then
			local recipeKey, recipe, recipeComplete = ReadRecipe(
				index, recipeName, false, altVerb, isAlchemy)
			if not recipeComplete then
				complete = false
				break
			end
			recipes[recipeKey] = recipe
			recipeCount = recipeCount + 1
		end
	end
	complete = complete and recipeCount > 0
	if complete then
		SaveProfession(name, currentLevel, maxLevel, recipes)
	end
	RestoreTradeSkillHeaders(collapsedHeaders)
	ignoreTradeSkillUpdatesUntil = GetTime() + 0.25
	scanningTradeSkill = false
	return complete
end

local function RestoreCraftHeaders(collapsedHeaders)
	for index = GetNumCrafts(), 1, -1 do
		local headerName, _, headerType = GetCraftInfo(index)
		if headerType == "header" and collapsedHeaders[headerName] then
			CollapseCraftSkillLine(index)
		end
	end
end

local function ScanCraft()
	if scanningCraft then
		return true
	end
	local name = GetCraftDisplaySkillLine()
	if not name then
		return true
	end
	scanningCraft = true
	-- The Craft API has the same visibility rule as TradeSkill: collapsed headers
	-- must be opened temporarily or their recipes would disappear from saved data.
	local collapsedHeaders = {}
	for index = 1, GetNumCrafts() do
		local headerName, _, headerType, _, isExpanded = GetCraftInfo(index)
		if headerType == "header" and not isExpanded then
			collapsedHeaders[headerName] = true
		end
	end
	if next(collapsedHeaders) then
		ExpandCraftSkillLine(0)
	end
	local recipes = {}
	local complete = true
	local recipeCount = 0
	for index = 1, GetNumCrafts() do
		local recipeName, _, recipeType = GetCraftInfo(index)
		if recipeName and recipeType ~= "header" and recipeType ~= "subheader" then
			local recipeKey, recipe, recipeComplete = ReadRecipe(index, recipeName, true)
			if not recipeComplete then
				complete = false
				break
			end
			recipes[recipeKey] = recipe
			recipeCount = recipeCount + 1
		end
	end
	complete = complete and recipeCount > 0
	if complete then
		SaveProfession(name, nil, nil, recipes)
	end
	RestoreCraftHeaders(collapsedHeaders)
	ignoreCraftUpdatesUntil = GetTime() + 0.25
	scanningCraft = false
	return complete
end

local QueueTradeSkillScan, QueueCraftScan

local function RunTradeSkillScan()
	tradeSkillScanPending = false
	if not ScanTradeSkill() and tradeSkillScanAttempt < 6 then
		QueueTradeSkillScan(0.2, tradeSkillScanAttempt + 1)
	end
end

local function RunCraftScan()
	craftScanPending = false
	if not ScanCraft() and craftScanAttempt < 6 then
		QueueCraftScan(0.2, craftScanAttempt + 1)
	end
end

-- A zero-second timer defers scanning until the next frame, after Blizzard
-- finishes the current profession event. Bounded retries wait for missing data.
QueueTradeSkillScan = function(delay, attempt)
	if tradeSkillScanPending then
		return
	end
	tradeSkillScanPending = true
	tradeSkillScanAttempt = attempt or 1
	C_Timer.After(delay or 0, RunTradeSkillScan)
end

QueueCraftScan = function(delay, attempt)
	if craftScanPending then
		return
	end
	craftScanPending = true
	craftScanAttempt = attempt or 1
	C_Timer.After(delay or 0, RunCraftScan)
end

function module:GetCraftRecipeSpellID(index)
	local spellID = GetSpellID(GetCraftRecipeLink(index))
	if spellID then
		return spellID
	end
	return self:GetKnownRecipeSpellID(GetCraftInfo(index))
end

function module:GetTradeSkillRecipeSpellID(index)
	local spellID = GetSpellID(GetTradeSkillRecipeLink(index))
	if spellID then
		return spellID
	end
	return self:GetKnownRecipeSpellID(GetTradeSkillInfo(index))
end

function module:TRADE_SKILL_SHOW()
	QueueTradeSkillScan()
end

function module:TRADE_SKILL_UPDATE()
	if not scanningTradeSkill and GetTime() >= ignoreTradeSkillUpdatesUntil then
		QueueTradeSkillScan(0.05)
	end
end

function module:CRAFT_SHOW()
	QueueCraftScan()
end

function module:CRAFT_UPDATE()
	if not scanningCraft and GetTime() >= ignoreCraftUpdatesUntil then
		QueueCraftScan(0.05)
	end
end

function module:SKILL_LINES_CHANGED()
	-- An empty primary-profession list is valid after abandoning the last one.
	QueueProfessionReconcile(true)
end

function module:OnEnable()
	self:RegisterEvent("TRADE_SKILL_SHOW")
	self:RegisterEvent("TRADE_SKILL_UPDATE")
	self:RegisterEvent("CRAFT_SHOW")
	self:RegisterEvent("CRAFT_UPDATE")
	self:RegisterEvent("SKILL_LINES_CHANGED")
	-- Empty results during login are ambiguous. Retry incomplete data, but retain
	-- saved professions until a skill-line change confirms an empty primary list.
	QueueProfessionReconcile(false)
end