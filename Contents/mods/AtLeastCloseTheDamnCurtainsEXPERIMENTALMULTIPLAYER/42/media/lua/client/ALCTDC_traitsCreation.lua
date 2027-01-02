-- =============================================================================
-- ALCTDC_traitsCreation.lua   (CLIENT)
-- =============================================================================
-- Character creation follows the sandbox:
--  * a trait's cost (and the cost shown in the lists) comes from its setting,
--    and the points left follow when it changes after the trait was picked;
--  * a trait is only offered in the activation mode that uses it, and when at
--    least one of its features does something;
--  * a trait set to cost 0 is still offered, for free (the game would hide it);
--  * each description lists what the trait gives with the current settings.
-- =============================================================================

ALCTDC = ALCTDC or {}
ALCTDC.Traits = ALCTDC.Traits or {}
local T = ALCTDC.Traits

-- ============================ COSTS ========================================
-- The game has no setter for a trait's cost, but the creation screen reads it
-- from Lua: only our traits answer differently.

local function classIndex(class)
    local mt = __classmetatables and class and __classmetatables[class]
    local index = mt and mt.__index
    if type(index) == "table" then return index end
end

local function patchMethod(index, name, replace)
    local saved = "ALCTDCBase_" .. name
    if index[saved] then return end
    local base = index[name]
    if not base then return end
    index[saved] = base
    index[name] = function(self, ...)
        local ok, value = pcall(replace, self)
        if ok and value ~= nil then return value end
        return base(self, ...)
    end
end

-- As the game writes it: a good trait "-2", a bad one "+3", free "".
local function label(cost)
    if cost == 0 then return "" end
    return (cost > 0 and "-" or "+") .. tostring(math.abs(cost))
end

local function ourCost(def)
    local t = T.entryOf(def:getType())
    if t then return T.cost(t) end
end

local patchedCosts = pcall(function()
    local index = classIndex(CharacterTraitDefinition.class)
    if not index then error("no class index") end
    patchMethod(index, "getCost", ourCost)
    patchMethod(index, "getRightLabel", function(def)
        local cost = ourCost(def)
        if cost ~= nil then return label(cost) end
    end)
end)
if not patchedCosts then ALCTDC.warn("Trait costs from the sandbox are not available; the scripts' costs are used.") end

-- ============================ DESCRIPTIONS =================================

local function pct(i)
    local f = ALCTDC.DURABILITY_FRACTIONS[i]
    return f and (tostring(math.floor(f * 100 + 0.5)) .. "%") or "?"
end

local function amount(random, n, randomText)
    if random then return randomText end
    return tostring(n)
end

local SIDES = { [ALCTDC.WINMODE_INTERIOR] = "UI_ALCTDC_TraitGives_SideInterior",
                [ALCTDC.WINMODE_EXTERIOR] = "UI_ALCTDC_TraitGives_SideExterior",
                [ALCTDC.WINMODE_BOTH] = "UI_ALCTDC_TraitGives_SideBoth" }

local function deviceLine(key, on, channelKey, channel, volume)
    local state = getText(on and "UI_ALCTDC_TraitGives_On" or "UI_ALCTDC_TraitGives_Off")
    return getText(key, state, getText(channelKey .. tostring(channel)),
        getText("Sandbox_ALCTDC_DeviceVolumes_option" .. tostring(volume)))
end

-- The lines one feature adds to a description (none if it does nothing).
local function featureLines(f, cfg, lines)
    local function add(key, ...) table.insert(lines, getText(key, ...)) end
    if not T.featureWorks(f, cfg) then return end
    if f == "curtains" then
        add(cfg.addSheets and "UI_ALCTDC_TraitGives_CurtainsSheets" or "UI_ALCTDC_TraitGives_Curtains")
    elseif f == "light" then
        add("UI_ALCTDC_TraitGives_Light")
    elseif f == "windows" then
        local planks = (cfg.planksMin == cfg.planksMax) and tostring(cfg.planksMin)
            or (tostring(cfg.planksMin) .. "-" .. tostring(cfg.planksMax))
        add("UI_ALCTDC_TraitGives_Windows", getText(SIDES[cfg.windowBarricadeMode] or SIDES[ALCTDC.WINMODE_EXTERIOR]), planks)
        if cfg.restrictToFirstFloor then add("UI_ALCTDC_TraitGives_GroundFloor") end
    elseif f == "doors" then
        add("UI_ALCTDC_TraitGives_Doors", pct(cfg.doorsHammerDurability))
    elseif f == "hammer" then
        add("UI_ALCTDC_TraitGives_Hammer", pct(cfg.hammerDurability))
    elseif f == "nails" then
        add("UI_ALCTDC_TraitGives_Nails", amount(cfg.nailsRandom, cfg.nailsAmount, "1-9"))
    elseif f == "planks" then
        add("UI_ALCTDC_TraitGives_Planks", amount(cfg.planksRandom, cfg.planksAmount, "1-3"))
    elseif f == "food" then
        add("UI_ALCTDC_TraitGives_Food", getText("Sandbox_ALCTDC_GiveFoodAmounts_option" .. tostring(cfg.foodAmount)))
        if cfg.foodDependsOnScarcity then add("UI_ALCTDC_TraitGives_FoodScarcity") end
    elseif f == "weapon" then
        add("UI_ALCTDC_TraitGives_Weapon", getText("Sandbox_ALCTDC_GiveWeapons_option" .. tostring(cfg.weaponChoice)),
            pct(cfg.weaponDurability))
    elseif f == "flashlight" then
        add("UI_ALCTDC_TraitGives_Flashlight")
    elseif f == "watch" then
        add("UI_ALCTDC_TraitGives_Watch")
    elseif f == "pencil" then
        add("UI_ALCTDC_TraitGives_Pencil")
    elseif f == "underwear" then
        add("UI_ALCTDC_TraitGives_Underwear")
    elseif f == "key" then
        add("UI_ALCTDC_TraitGives_Key")
    elseif f == "tv" then
        table.insert(lines, deviceLine("UI_ALCTDC_TraitGives_TV", cfg.tvOn, "Sandbox_ALCTDC_TVChannels_option",
            cfg.tvChannel, cfg.tvVolume))
    elseif f == "radio" then
        table.insert(lines, deviceLine("UI_ALCTDC_TraitGives_Radio", cfg.radioOn, "Sandbox_ALCTDC_RadioChannels_option",
            cfg.radioChannel, cfg.radioVolume))
    end
end

function T.describe(t, cfg)
    local lines = { getText("UI_trait_ALCTDC_" .. t.ui .. "Desc") }
    for _, f in ipairs(t.features) do featureLines(f, cfg, lines) end
    return table.concat(lines, "\n")
end

-- Descriptions are rebuilt when the settings changed.
local lastSignature = nil

function T.syncDescriptions()
    local cfg = ALCTDC.getConfig()
    local sig = {}
    for k, v in pairs(cfg) do table.insert(sig, tostring(k) .. "=" .. tostring(v)) end
    table.sort(sig)
    sig = table.concat(sig, "|")
    if sig == lastSignature then return end
    lastSignature = sig
    for _, t in ipairs(T.LIST) do
        local trait = T.trait(t.key)
        local def = trait and CharacterTraitDefinition.getCharacterTraitDefinition(trait)
        if def then pcall(function() def:setDescription(T.describe(t, cfg)) end) end
    end
end

-- ============================ CREATION SCREEN ==============================

-- On a server, how many characters this player already had comes from the
-- server's count (the ALCTDC_Characters global mod data, asked for when the
-- creation screen needs it). state: nil (not asked), "asked" or "known".
T.serverCount = T.serverCount or { state = nil, n = nil }

local function askServerCount()
    if T.serverCount.state then return end
    T.serverCount.state = "asked"
    local ok = pcall(function() ModData.request("ALCTDC_Characters") end)
    ALCTDC.log(ok and "Asking the server how many characters you had." or "Could not ask the server how many characters you had.")
end

-- The number the character being created will get in this save (1 = the
-- first), or "pending" while the server has not answered.
function T.nextCharacterIndex()
    -- After a death in this session: the character who just died.
    if ALCTDC.lastCharIndex then return ALCTDC.lastCharIndex + 1 end
    if isClient() then
        if T.serverCount.state == "known" then return T.serverCount.n + 1 end
        askServerCount()
        return "pending"
    end
    local inGame = MainScreen and MainScreen.instance and MainScreen.instance.inGame
    -- Singleplayer from the main menu: a new game.
    if not inGame then return 1 end
    -- A singleplayer save loaded with a dead character.
    local data = ModData.get("ALCTDC_Characters")
    return ((data and data.sp0) or 0) + 1
end

-- "Characters affected": the traits are only offered to those characters
-- (not before the server said which character this is).
function T.offered(t)
    if not T.available(t) then return false end
    local n = T.nextCharacterIndex()
    if n == "pending" then return false end
    return ALCTDC.isEnabledForCharacter(ALCTDC.getConfig().enabledFor, n)
end

local function hidden(def)
    if not def or not def.getType then return false end
    local t = T.entryOf(def:getType())
    if t == nil then return T.isLegacy(def:getType()) end
    return not T.offered(t)
end
T.isHidden = hidden

-- The game lists only traits with a cost: ours at 0 are added here, good ones
-- with the good traits, bad ones with the bad.
local function addFreeTraits(screen, list, bad)
    for _, t in ipairs(T.LIST) do
        if (t.cost < 0) == bad and T.cost(t) == 0 and T.offered(t) then
            local trait = T.trait(t.key)
            local def = trait and CharacterTraitDefinition.getCharacterTraitDefinition(trait)
            if def and not screen:isTraitExcluded(def) and not list:contains(def:getLabel()) then
                list:addItem(def:getLabel(), def, def:getDescription())
            end
        end
    end
end

-- Points: the screen takes a trait's cost off when it is picked. When the
-- sandbox changes that cost afterwards (back to the sandbox settings with the
-- trait already chosen, or loaded from a preset), the points left must follow.
local function countedCosts(screen)
    screen.ALCTDC_counted = screen.ALCTDC_counted or {}
    return screen.ALCTDC_counted
end

local function ourSelected(screen)
    local found = {}
    local list = screen.listboxTraitSelected
    for i, item in ipairs(list and list.items or {}) do
        local def = item.item
        local t = def and def.getType and T.entryOf(def:getType())
        if t then table.insert(found, { index = i, def = def, t = t }) end
    end
    return found
end

local function fixPoints(screen)
    local counted = countedCosts(screen)
    for _, s in ipairs(ourSelected(screen)) do
        local now = s.def:getCost()
        local before = counted[s.t.key]
        if before == nil then
            counted[s.t.key] = now
        elseif before ~= now then
            screen.pointToSpend = screen.pointToSpend - (now - before)
            counted[s.t.key] = now
        end
    end
end

-- Chosen traits of ours the settings no longer offer are taken off.
local function dropHidden(screen)
    local found = ourSelected(screen)
    for k = #found, 1, -1 do
        if not T.offered(found[k].t) then screen:removeTrait(found[k].index) end
    end
end

-- The traits already chosen keep the description they had when picked.
local function refreshSelected(screen)
    local list = screen.listboxTraitSelected
    for _, item in ipairs(list and list.items or {}) do
        if item.item and item.item.getDescription then item.tooltip = item.item:getDescription() end
    end
end

-- The server answered: the lists are filled again with the traits this
-- character is offered.
local function onServerCount(key, data)
    if key ~= "ALCTDC_Characters" then return end
    local user = getClientUsername and getClientUsername() or nil
    local n = 0
    if type(data) == "table" and user and tonumber(data[user]) then n = tonumber(data[user]) end
    T.serverCount.state, T.serverCount.n = "known", n
    ALCTDC.log("The server says you had " .. tostring(n) .. " character(s) in this save.")
    pcall(function()
        local screen = CharacterCreationProfession.instance
        if screen and screen.repopulateTraitLists and screen.listboxTraitSelected then
            fixPoints(screen)
            dropHidden(screen)
            screen:repopulateTraitLists()
            refreshSelected(screen)
        end
    end)
end
if Events.OnReceiveGlobalModData then Events.OnReceiveGlobalModData.Add(onServerCount) end

-- A character was created: the next creation asks the server again.
if Events.OnCreatePlayer then
    Events.OnCreatePlayer.Add(function() T.serverCount.state, T.serverCount.n = nil, nil end)
end

local function patchCreation()
    local C = CharacterCreationProfession
    if not C or C.ALCTDC_patched then return end
    C.ALCTDC_patched = true

    -- "Play" on the sandbox screen shows character creation BEFORE it saves
    -- the settings, so the lists were filled with the previous ones.
    local S = SandboxOptionsScreen
    if S and S.setSandboxVars and not S.ALCTDC_patched then
        S.ALCTDC_patched = true
        local origSet = S.setSandboxVars
        S.setSandboxVars = function(self, ...)
            local r = origSet(self, ...)
            pcall(function()
                local screen = MainScreen.instance and MainScreen.instance.charCreationProfession
                if screen and screen.repopulateTraitLists then
                    fixPoints(screen)
                    dropHidden(screen)
                    screen:repopulateTraitLists()
                    refreshSelected(screen)
                end
            end)
            return r
        end
    end

    local origAdd, origRemove = C.addTrait, C.removeTrait
    C.addTrait = function(self, trait, ...)
        local t = trait and trait.getType and T.entryOf(trait:getType())
        local list = self.listboxTraitSelected
        local had = t and list and list:contains(trait:getLabel())
        local cost = t and trait:getCost()
        local r = origAdd(self, trait, ...)
        if t and not had then countedCosts(self)[t.key] = cost end
        return r
    end
    C.removeTrait = function(self, index, ...)
        local list = self.listboxTraitSelected
        local item = list and list:getItem(index)
        local def = item and item.item
        local t = def and def.getType and T.entryOf(def:getType())
        local counted = countedCosts(self)
        local before, now = t and counted[t.key], t and def:getCost()
        local r = origRemove(self, index, ...)
        if t and not list:contains(def:getLabel()) then
            -- The game gave back the current cost: give back what was taken.
            if before ~= nil and now ~= nil then self.pointToSpend = self.pointToSpend - now + before end
            counted[t.key] = nil
        end
        return r
    end

    local origGood, origBad, origExcluded = C.populateTraitList, C.populateBadTraitList, C.isTraitExcluded
    C.populateTraitList = function(self, list)
        pcall(T.syncDescriptions)
        pcall(fixPoints, self)
        local r = origGood(self, list)
        pcall(addFreeTraits, self, list, false)
        pcall(refreshSelected, self)
        return r
    end
    C.populateBadTraitList = function(self, list)
        pcall(T.syncDescriptions)
        local r = origBad(self, list)
        pcall(addFreeTraits, self, list, true)
        return r
    end
    C.isTraitExcluded = function(self, trait)
        if hidden(trait) then return true end
        return origExcluded(self, trait)
    end
end

Events.OnGameBoot.Add(patchCreation)
-- Also in game, so the character info panel shows the descriptions.
Events.OnGameStart.Add(function() pcall(T.syncDescriptions) end)
