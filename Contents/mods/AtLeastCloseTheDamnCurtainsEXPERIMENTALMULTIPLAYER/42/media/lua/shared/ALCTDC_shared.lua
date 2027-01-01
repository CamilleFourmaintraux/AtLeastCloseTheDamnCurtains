-- =============================================================================
-- ALCTDC_shared.lua   (loaded on client AND server)
-- =============================================================================
-- Namespace + logging + config. "ALCTDC" = At Least Close The Damn Curtains.
-- =============================================================================

ALCTDC = ALCTDC or {}

function ALCTDC.log(msg)
    print("[ALCTDC] " .. tostring(msg))
end

-- Warnings are ALWAYS printed (unlike debug logs), so a misconfiguration is
-- visible in the console without crashing the game.
function ALCTDC.warn(msg)
    print("[ALCTDC] WARNING: " .. tostring(msg))
end

-- Window barricade side mode (1-based, matches sandbox-options order).
ALCTDC.WINMODE_NONE     = 1
ALCTDC.WINMODE_INTERIOR = 2
ALCTDC.WINMODE_EXTERIOR = 3
ALCTDC.WINMODE_BOTH     = 4

-- Durability preset -> fraction of max condition. Shared by hammer AND weapon.
ALCTDC.DURABILITY_FRACTIONS = { 0.10, 0.25, 0.50, 0.75, 0.90, 1.00 }
-- Kept for backwards compatibility with existing references.
ALCTDC.HAMMER_FRACTIONS = ALCTDC.DURABILITY_FRACTIONS

-- Food amount preset -> multiplier applied to the base can count.
-- 1 = None (disabled), then Very Low .. Very High.
ALCTDC.FOOD_MULTIPLIERS = { 0.0, 0.2, 0.5, 1.0, 1.5, 2.0 }
ALCTDC.FOODAMT_NONE = 1

-- Defaults used as fallback when a min/max range is invalid.
ALCTDC.DEFAULT_PLANK_MIN = 2
ALCTDC.DEFAULT_PLANK_MAX = 3

-- How the mod is activated (1-based, matches sandbox-options order).
ALCTDC.ACTIVATION_ALWAYS = 1   -- every character gets every feature
ALCTDC.ACTIVATION_OFF    = 2   -- nothing
ALCTDC.ACTIVATION_ONE    = 3   -- Prepared: every feature
ALCTDC.ACTIVATION_TWO    = 4   -- Aware: the house; Ready: the supplies

-- Which characters the mod applies to (1-based, matches sandbox-options order).
ALCTDC.CHARS_ALL            = 1
ALCTDC.CHARS_FIRST_ONLY     = 2
ALCTDC.CHARS_FIRST_TWO      = 3
ALCTDC.CHARS_ALL_BUT_FIRST  = 4

function ALCTDC.isEnabledForCharacter(mode, index)
    if mode == ALCTDC.CHARS_FIRST_ONLY then return index == 1 end
    if mode == ALCTDC.CHARS_FIRST_TWO then return index <= 2 end
    if mode == ALCTDC.CHARS_ALL_BUT_FIRST then return index >= 2 end
    return true
end

-- An IsoBarricade with no planks still blocks climbing but can't be removed by the player.
-- Barricade The Door (Workshop 3807705597) blocks a door with a chair: an
-- invisible IsoBarricade with no planks, marked in its mod data. It is
-- meant to be there, so it is never treated as a stray one.
local function isOtherModBarricade(b)
    local md = b.hasModData and b:hasModData() and b:getModData() or nil
    return md ~= nil and md.chairBarricadeNative == true
end

local function isEmptyBarricade(b)
    return b and b.getNumPlanks and b:getNumPlanks() == 0 and not isOtherModBarricade(b)
        and not (b.isMetal and b:isMetal()) and not (b.isMetalBar and b:isMetalBar())
end

local function removeFromSquare(sq, obj)
    if not pcall(function() sq:transmitRemoveItemFromSquare(obj) end) then
        pcall(function() sq:RemoveTileObject(obj) end)
    end
end

-- Remove empty barricades on either side of a window/door. Returns the count removed.
function ALCTDC.removeEmptyBarricades(obj)
    local removed = 0
    for _, getter in ipairs({ "getBarricadeOnSameSquare", "getBarricadeOnOppositeSquare" }) do
        local b = obj and obj[getter] and obj[getter](obj) or nil
        if isEmptyBarricade(b) and b:getSquare() then
            removeFromSquare(b:getSquare(), b)
            removed = removed + 1
        end
    end
    return removed
end

-- Remove empty barricades on every square within `radius` of `sq`. Returns the count removed.
function ALCTDC.removeEmptyBarricadesAround(sq, radius)
    if not sq then return 0 end
    local cell = getCell()
    local removed = 0
    for dx = -radius, radius do
        for dy = -radius, radius do
            local s = cell and cell:getGridSquare(sq:getX() + dx, sq:getY() + dy, sq:getZ())
            local objects = s and s:getObjects()
            if objects then
                for i = objects:size() - 1, 0, -1 do
                    local o = objects:get(i)
                    if instanceof(o, "IsoBarricade") and isEmptyBarricade(o) then
                        removeFromSquare(s, o)
                        removed = removed + 1
                    end
                end
            end
        end
    end
    return removed
end

-- Admin/debug actions. Multiplayer: only roles with the vanilla debug context
-- menu capability (admin by default). In B42 a regular player's access level is
-- a role name such as "user", not "none", so the old access-level test let
-- everyone through. Singleplayer: debug mode or a staff access level, as before.
function ALCTDC.canUseAdminAction(player)
    if not player then return false end
    if isClient() or isServer() then
        local ok, allowed = pcall(function()
            local role = player:getRole()
            return role ~= nil and role:hasCapability(Capability.UseDebugContextMenu)
        end)
        return ok and allowed == true
    end
    if getDebug and getDebug() then return true end
    local ok, lvl = pcall(function() return player:getAccessLevel() end)
    if ok and lvl and lvl ~= "" and string.lower(tostring(lvl)) ~= "none" then return true end
    return false
end

-- Multiplayer client: ask the server. Singleplayer or server: run the handler directly.
function ALCTDC.request(player, command, args)
    args = args or {}
    if isClient() then
        sendClientCommand(player, "ALCTDC", command, args)
        return nil
    end
    if ALCTDC.onClientCommand then
        return ALCTDC.onClientCommand("ALCTDC", command, player, args)
    end
end

-- One ALCTDC sandbox option. The live options first: in character creation
-- SandboxVars may still hold the values of the previous game.
function ALCTDC.readOption(name)
    local ok, v = pcall(function()
        local o = getSandboxOptions():getOptionByName("ALCTDC." .. name)
        return o and o:getValue()
    end)
    if ok and v ~= nil then return v end
    local sv = SandboxVars.ALCTDC
    return sv and sv[name]
end

function ALCTDC.getConfig()
    local sv = setmetatable({}, { __index = function(_, k) return ALCTDC.readOption(k) end })

    -- Invalid range (max < min): fall back to defaults and warn, never crash.
    local pMin = sv.PlanksMinRandomAmount or ALCTDC.DEFAULT_PLANK_MIN
    local pMax = sv.PlanksMaxRandomAmount or ALCTDC.DEFAULT_PLANK_MAX
    if pMax < pMin then
        ALCTDC.warn("Barricade plank range is invalid (min=" .. tostring(pMin)
            .. " > max=" .. tostring(pMax) .. "). Falling back to defaults ("
            .. ALCTDC.DEFAULT_PLANK_MIN .. "-" .. ALCTDC.DEFAULT_PLANK_MAX
            .. "). Please fix your sandbox settings.")
        pMin = ALCTDC.DEFAULT_PLANK_MIN
        pMax = ALCTDC.DEFAULT_PLANK_MAX
    end

    -- What each feature does, and whether it is on. With an activation by
    -- trait, a character only gets the features of their trait (see
    -- ALCTDC_traits.lua and ALCTDC.getConfigFor).
    return {
        activation           = sv.ActivationMode or ALCTDC.ACTIVATION_ALWAYS,
        enabledFor           = sv.EnabledForCharacters or ALCTDC.CHARS_ALL,
        removeZombiesOnRespawn = (sv.RemoveZombiesOnRespawn ~= false),
        disableHouseAlarms   = (sv.DisableHouseAlarms ~= false),  -- default true
        closeCurtains        = (sv.CloseCurtains ~= false),
        addSheets            = (sv.AddSheets ~= false),

        -- Barricading is driven by WindowBarricadeMode (None by default) and
        -- BarricadeDoors (false by default).
        windowBarricadeMode  = sv.WindowBarricadeMode or ALCTDC.WINMODE_NONE,
        barricadeDoors       = (sv.BarricadeDoors == true),
        planksMin            = pMin,
        planksMax            = pMax,
        -- Barricades only on the ground floor (Z=0) unless disabled. Curtains
        -- and sheets are unaffected and still applied on every floor.
        restrictToFirstFloor = (sv.RestrictBarricadesToFirstFloor ~= false),  -- default true

        giveHammer           = (sv.GiveHammerToPlayer == true),  -- default false
        hammerDurability     = sv.HammerDurability or 4,
        -- Barricaded doors come with a hammer when you have none.
        hammerIfNone         = (sv.BarricadeDoors == true),
        doorsHammerDurability = sv.DoorsHammerDurability or 1,

        -- An amount of 0 means "give none". Defaults 0.
        nailsAmount          = sv.NailsAmount or 0,
        nailsRandom          = (sv.NailsRandomAmount == true),
        planksAmount         = sv.PlanksAmount or 0,
        planksRandom         = (sv.PlanksRandomAmount == true),

        -- Food: enum amount (1=None default) + optional dependency on food scarcity.
        foodAmount           = sv.GiveFoodAmount or ALCTDC.FOODAMT_NONE,
        foodDependsOnScarcity = (sv.DependOnFoodScarcity ~= false),  -- default true

        -- Weapon: enum choice (1=None default) + shared durability preset.
        weaponChoice         = sv.GiveWeapon or 1,
        weaponDurability     = sv.WeaponDurability or 4,  -- default 4 = high

        givePencil           = (sv.GivePencil == true),
        giveWatch            = (sv.GiveWatch == true),
        giveUnderwear        = (sv.GiveUnderwear == true),
        giveFlashlight       = (sv.GiveFlashlight == true),
        giveHouseKey         = (sv.GiveHouseKey ~= false),  -- default true

        turnOnLight          = (sv.TurnOnLight ~= false),  -- default true

        -- TV / radio. on/off is independent of the preset channel/volume.
        configureTV          = true,
        configureRadio       = true,
        tvOn                 = (sv.TVOn == true),
        tvChannel            = sv.TVChannel or 1,   -- 1 = Unchanged
        tvVolume             = sv.TVVolume or 3,    -- 3 = Lowest (10%)
        radioOn              = (sv.RadioOn == true),
        radioChannel         = sv.RadioChannel or 1,
        radioVolume          = sv.RadioVolume or 3,
    }
end

-- The config of one character: the sandbox config, limited to the features
-- their trait gives when the mod is activated by trait. opts.admin: the admin
-- menu's manual run, which applies every house feature.
function ALCTDC.getConfigFor(player, opts)
    local cfg = ALCTDC.getConfig()
    local T = ALCTDC.Traits
    if not (T and T.featuresOf) then return cfg end
    local F = (opts and opts.admin) and T.HOUSE or T.featuresOf(player, cfg)
    return T.applyFeatures(cfg, F)
end

-- Weapon preset (1-based, matches sandbox-options order). Index 1 = none.
-- Hammer is intentionally NOT here -- it has its own dedicated option.
-- IDs confirmed against B42 vanilla; instanceItem() is guarded and logs a
-- warning if one is ever wrong, so a bad ID is skipped rather than crashing.
ALCTDC.WEAPON_ITEMS = {
    nil,                       -- 1:  No weapon
    "Base.KitchenKnife",       -- 2:  Kitchen knife (default)
    "Base.Wrench",             -- 3:  Wrench
    "Base.Broom",              -- 4:  Broom
    "Base.Mop",                -- 5:  Mop
    "Base.BaseballBat",        -- 6:  Baseball bat
    "Base.GardenFork",         -- 7:  Garden fork
    "Base.Shovel",             -- 8:  Shovel
    "Base.Handiknife",         -- 9:  Handi-knife
    "Base.Multitool",          -- 10: Multi-tool
    "Base.HuntingKnife",       -- 11: Hunting knife
    "Base.HandAxe",            -- 12: Hatchet
    "Base.WoodAxe",            -- 13: Wood axe
    "Base.Axe",                -- 14: Firefighter axe (vanilla "Axe")
    "Base.Crowbar",            -- 15: Crowbar
    "Base.Katana",             -- 16: Katana
    "Base.Pistol",             -- 17: M9 handgun (loaded)
}
-- Index of the pistol, so we know to load it after spawning.
ALCTDC.WEAPON_PISTOL_INDEX = 17

-- Canned / non-perishable foods (full confirmed B42 vanilla list).
ALCTDC.CANNED_FOODS = {
    "Base.TinnedBeans",
    "Base.CannedCarrots2",
    "Base.CannedChili",
    "Base.CannedCorn",
    "Base.CannedCornedBeef",
    "Base.Dogfood",
    "Base.CannedMilk",
    "Base.CannedFruitBeverage",
    "Base.CannedFruitCocktail",
    "Base.CannedMushroomSoup",
    "Base.CannedPeaches",
    "Base.CannedPeas",
    "Base.CannedPineapple",
    "Base.CannedPotato2",
    "Base.CannedSardines",
    "Base.CannedBolognese",
    "Base.CannedTomato2",
    "Base.TunaTin",
    "Base.TinnedSoup",
}

-- Volume preset (1-based). Index 1 = Unchanged (leave as-is).
ALCTDC.DEVICE_VOLUMES = { nil, 0.0, 0.10, 0.25, 0.50, 0.75, 1.00 }
ALCTDC.VOLUME_HIGHEST = 7

-- TV channel preset (1-based). Index 1 = Unchanged (let vanilla decide).
ALCTDC.TV_CHANNELS = {
    nil,  -- 1: Unchanged
    200,  -- Triple-N
    201,  -- WBLN News
    203,  -- Life and Living TV
    204,  -- TURBO TV
    205,  -- PawsTV
    206,  -- KPATV
    207,  -- Music Video Channel
    208,  -- National Sports TV
    209,  -- Brannan Movie Channel
    210,  -- GBC
}

-- Radio channel preset (1-based). Frequencies in kHz. Index 1 = Unchanged.
ALCTDC.RADIO_CHANNELS = {
    nil,  -- 1: Unchanged
    89400,   -- Hitz FM
    91200,   -- Civilian Radio
    93200,   -- LBMW Kentucky Radio
    94200,   -- Upper South Radio
    98000,   -- NNR Radio
    101200,  -- KnoxTalk Radio
    107600,  -- Unknown Frequency
}

-- ============================ TV / RADIO ===================================

-- Runs on the client in multiplayer (see applyToBuilding), directly in singleplayer.

-- Apply a preset channel + volume + on/off to one device (TV or radio).
local function applyDevice(deviceData, isTV, cfg)
    if not deviceData then return end
    pcall(function()
        local chanTable = isTV and ALCTDC.TV_CHANNELS or ALCTDC.RADIO_CHANNELS
        local chanPreset = isTV and cfg.tvChannel or cfg.radioChannel
        local volPreset  = isTV and cfg.tvVolume or cfg.radioVolume
        local turnOn     = isTV and cfg.tvOn or cfg.radioOn
        -- Only the devices this character's traits set up.
        if isTV and cfg.configureTV == false then return end
        if not isTV and cfg.configureRadio == false then return end

        -- Channel: index 1 = Unchanged (leave as-is), else a channel value.
        local chan = chanTable[chanPreset]
        if type(chan) == "number" and deviceData.setChannel then
            deviceData:setChannel(chan)
        end

        -- Volume: index 1 = Unchanged (leave as-is), else a float 0.0..1.0.
        local vol = ALCTDC.DEVICE_VOLUMES[volPreset]
        if vol ~= nil and deviceData.setDeviceVolume then
            deviceData:setDeviceVolume(vol)
        end

        -- On/off.
        if deviceData.setIsTurnedOn then
            deviceData:setIsTurnedOn(turnOn == true)
        end
        -- Sync to clients.
        if deviceData.transmitPresets then deviceData:transmitPresets() end
    end)
end

-- Scan the building for TV/radio objects and configure them.
function ALCTDC.configureDevices(player, buildingDef, cfg)
    if not buildingDef or not buildingDef.getRooms then return end
    local rooms = buildingDef:getRooms()
    for i = 0, rooms:size() - 1 do
        local rdef = rooms:get(i)
        local iroom = rdef and rdef:getIsoRoom()
        if iroom then
            local squares = iroom:getSquares()
            if squares then
                for s = 0, squares:size() - 1 do
                    local sq = squares:get(s)
                    if sq then
                        local objects = sq:getObjects()
                        for k = 0, objects:size() - 1 do
                            local o = objects:get(k)
                            -- TVs and radios placed in the world are IsoWaveSignal objects.
                            if instanceof(o, "IsoWaveSignal") then
                                local dd = o:getDeviceData()
                                if dd then applyDevice(dd, dd:getIsTelevision() == true, cfg) end
                            end
                        end
                    end
                end
            end
        end
    end
end

return ALCTDC

