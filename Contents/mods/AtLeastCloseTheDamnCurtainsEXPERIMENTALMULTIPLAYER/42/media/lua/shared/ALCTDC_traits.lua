-- =============================================================================
-- ALCTDC_traits.lua   (loaded on client AND server)
-- =============================================================================
-- Every feature of the mod is given by a trait. A group trait gives several
-- features (Handyman's Kit: hammer, nails and planks) and can't be taken with
-- the traits it is made of. Each trait has two sandbox settings: enabled
-- (offered in character creation) and its cost (0 = free for everyone who
-- wants it). The other sandbox settings say how each feature works; a "None"
-- value takes the feature out of every trait.
-- =============================================================================

ALCTDC = ALCTDC or {}
ALCTDC.Traits = ALCTDC.Traits or {}
local T = ALCTDC.Traits

-- Features. House features change the starting house; item features give
-- something to carry.
T.HOUSE = { curtains = true, light = true, windows = true, doors = true, tv = true, radio = true }
T.ITEMS = { hammer = true, nails = true, planks = true, food = true, weapon = true,
            flashlight = true, watch = true, pencil = true, underwear = true }

-- key: lua key; id: trait id (its icon: ui/Traits/trait_alctdc_<key>.png); sv: sandbox prefix (<sv>Enabled, <sv>Cost);
-- ui: translation suffix (UI_trait_ALCTDC_<ui>);
-- cost: default points (negative = a bad trait that gives points); on: enabled by default.
T.LIST = {
    -- Groups
    { key = "secretive",       id = "alctdc:alctdc_secretive", sv = "Secretive",       ui = "Secretive",       cost = 2, on = true,
      features = { "curtains", "light" } },
    { key = "wellprepared",    id = "alctdc:alctdc_wellprepared", sv = "WellPrepared",    ui = "WellPrepared",    cost = 4, on = true,
      features = { "windows", "doors", "light" } },
    { key = "handymanskit",    id = "alctdc:alctdc_handymanskit", sv = "HandymansKit",    ui = "HandymansKit",    cost = 2, on = true,
      features = { "hammer", "nails", "planks" } },
    { key = "utilitykit",      id = "alctdc:alctdc_utilitykit", sv = "UtilityKit",      ui = "UtilityKit",      cost = 2, on = true,
      features = { "flashlight", "watch", "pencil", "underwear" } },
    { key = "couchpotato",     id = "alctdc:alctdc_couchpotato", sv = "CouchPotato",     ui = "CouchPotato",     cost = 1, on = true,
      features = { "tv", "radio" } },
    -- Alone
    { key = "stockpiler",      id = "alctdc:alctdc_stockpiler", sv = "Stockpiler",      ui = "Stockpiler",      cost = 2, on = true,
      features = { "food" } },
    { key = "armed",           id = "alctdc:alctdc_armed", sv = "Armed",           ui = "Armed",           cost = 3, on = true,
      features = { "weapon" } },
    -- One feature each (off by default: their group is on)
    { key = "drawncurtains",   id = "alctdc:alctdc_drawncurtains", sv = "DrawnCurtains",   ui = "DrawnCurtains",   cost = 1, on = false,
      features = { "curtains" } },
    { key = "lightson",        id = "alctdc:alctdc_lightson", sv = "LightsOn",        ui = "LightsOn",        cost = 1, on = false,
      features = { "light" } },
    { key = "boardedwindows",  id = "alctdc:alctdc_boardedwindows", sv = "BoardedWindows",  ui = "BoardedWindows",  cost = 3, on = false,
      features = { "windows" } },
    { key = "barricadeddoors", id = "alctdc:alctdc_barricadeddoors", sv = "BarricadedDoors", ui = "BarricadedDoors", cost = 2, on = false,
      features = { "doors" } },
    { key = "hammerlover",     id = "alctdc:alctdc_hammerlover", sv = "HammerLover",     ui = "HammerLover",     cost = 1, on = false,
      features = { "hammer" } },
    { key = "nailhoarder",     id = "alctdc:alctdc_nailhoarder", sv = "NailHoarder",     ui = "NailHoarder",     cost = 1, on = false,
      features = { "nails" } },
    { key = "lumberstash",     id = "alctdc:alctdc_lumberstash", sv = "LumberStash",     ui = "LumberStash",     cost = 1, on = false,
      features = { "planks" } },
    { key = "blackoutready",   id = "alctdc:alctdc_blackoutready", sv = "BlackoutReady",   ui = "BlackoutReady",   cost = 1, on = false,
      features = { "flashlight" } },
    { key = "punctual",        id = "alctdc:alctdc_punctual", sv = "Punctual",        ui = "Punctual",        cost = 1, on = false,
      features = { "watch" } },
    { key = "notetaker",       id = "alctdc:alctdc_notetaker", sv = "NoteTaker",       ui = "NoteTaker",       cost = 1, on = false,
      features = { "pencil" } },
    { key = "spareunderwear",  id = "alctdc:alctdc_spareunderwear", sv = "SpareUnderwear",  ui = "SpareUnderwear",  cost = 1, on = false,
      features = { "underwear" } },
    { key = "tvwatcher",       id = "alctdc:alctdc_tvwatcher", sv = "TVWatcher",       ui = "TVWatcher",       cost = 1, on = false,
      features = { "tv" } },
    { key = "radiolistener",   id = "alctdc:alctdc_radiolistener", sv = "RadioListener",   ui = "RadioListener",   cost = 1, on = false,
      features = { "radio" } },
    -- Bad traits
    { key = "negligent",       id = "alctdc:alctdc_negligent", sv = "Negligent",       ui = "Negligent",       cost = -3, on = true,
      features = { "negligent" } },
    { key = "oblivious",       id = "alctdc:alctdc_oblivious", sv = "Oblivious",       ui = "Oblivious",       cost = -2, on = true,
      features = { "oblivious" } },
}
T.BY_KEY, T.BY_ID = {}, {}
for _, t in ipairs(T.LIST) do
    T.BY_KEY[t.key] = t
    T.BY_ID[t.id] = t
    t.has = {}
    for _, f in ipairs(t.features) do t.has[f] = true end
end

-- Which traits can't be taken together (a group and the traits it is made of;
-- Negligent and the item traits; Oblivious and the house traits) is written in
-- scripts/ALCTDC_traits.txt (MutuallyExclusiveTraits).

local traitCache = {}

function T.trait(key)
    local t = traitCache[key]
    if t == nil then
        local ok, res = pcall(function()
            return CharacterTrait.get(ResourceLocation.of(T.BY_KEY[key].id))
        end)
        t = (ok and res) or false
        traitCache[key] = t
    end
    return t or nil
end

-- Which of ours a game trait is (its LIST entry), or nil.
function T.entryOf(trait)
    if trait == nil then return nil end
    local name = tostring(trait)
    for _, t in ipairs(T.LIST) do
        local ours = T.trait(t.key)
        if ours ~= nil and (ours == trait or tostring(ours) == name) then return t end
    end
    return nil
end

local readOption = ALCTDC.readOption
T.readOption = readOption

function T.enabled(t)
    local v = readOption(t.sv .. "Enabled")
    if v == nil then return t.on end
    return v == true
end

-- Cost as the game counts it: positive for a good trait, negative for a bad one.
-- The sandbox holds what the player sees: the points it costs, or gives.
function T.cost(t)
    local v = tonumber(readOption(t.sv .. "Cost"))
    if v == nil then return t.cost end
    v = math.max(0, math.floor(v + 0.5))
    return t.cost < 0 and -v or v
end

-- Features that do something with the current sandbox settings.
function T.featureWorks(f, cfg)
    cfg = cfg or ALCTDC.getConfig()
    if f == "windows" then return cfg.windowBarricadeMode ~= ALCTDC.WINMODE_NONE end
    if f == "nails" then return cfg.nailsRandom or (cfg.nailsAmount or 0) > 0 end
    if f == "planks" then return cfg.planksRandom or (cfg.planksAmount or 0) > 0 end
    if f == "food" then return cfg.foodAmount ~= ALCTDC.FOODAMT_NONE end
    if f == "weapon" then return (cfg.weaponChoice or 1) > 1 end
    return true
end

-- Offered in character creation: enabled, and at least one of its features works.
function T.available(t, cfg)
    if not T.enabled(t) then return false end
    for _, f in ipairs(t.features) do
        if T.featureWorks(f, cfg) then return true end
    end
    return false
end

-- Features of this character: their traits that are still enabled.
function T.featuresOf(player)
    local set = {}
    if not player then return set end
    for _, t in ipairs(T.LIST) do
        local trait = T.trait(t.key)
        if trait and T.enabled(t) and player:hasTrait(trait) then
            for f in pairs(t.has) do set[f] = true end
        end
    end
    return set
end

-- Every house feature some enabled trait gives (the admin menu's manual run).
function T.houseFeatures()
    local set = {}
    for _, t in ipairs(T.LIST) do
        if T.enabled(t) and not t.has.oblivious then
            for f in pairs(t.has) do if T.HOUSE[f] then set[f] = true end end
        end
    end
    return set
end

-- The sandbox config, narrowed to one set of features.
function T.applyFeatures(cfg, F)
    local c = {}
    for k, v in pairs(cfg) do c[k] = v end
    c.features = F
    c.closeCurtains = F.curtains == true
    c.addSheets = F.curtains == true and cfg.addSheets
    c.turnOnLight = F.light == true
    if not F.windows then c.windowBarricadeMode = ALCTDC.WINMODE_NONE end
    c.barricadeDoors = F.doors == true
    c.giveHammer = F.hammer == true
    -- Barricaded doors always come with a way out.
    c.hammerIfNone = F.doors == true and not F.hammer
    if not F.nails then c.nailsRandom, c.nailsAmount = false, 0 end
    if not F.planks then c.planksRandom, c.planksAmount = false, 0 end
    if not F.food then c.foodAmount = ALCTDC.FOODAMT_NONE end
    if not F.weapon then c.weaponChoice = 1 end
    c.giveFlashlight = F.flashlight == true
    c.giveWatch = F.watch == true
    c.givePencil = F.pencil == true
    c.giveUnderwear = F.underwear == true
    c.configureTV = F.tv == true
    c.configureRadio = F.radio == true
    c.negligent = F.negligent == true
    if F.oblivious then
        -- Everything open, every light on, TV and radio loud. Nothing already
        -- in place (barricades) is ever removed.
        c.oblivious = true
        c.closeCurtains, c.addSheets = false, false
        c.windowBarricadeMode, c.barricadeDoors = ALCTDC.WINMODE_NONE, false
        c.turnOnLight, c.allLights = true, true
        c.configureTV, c.configureRadio = true, true
        c.tvOn, c.radioOn = true, true
        c.tvVolume, c.radioVolume = ALCTDC.VOLUME_HIGHEST, ALCTDC.VOLUME_HIGHEST
    end
    return c
end

return T
