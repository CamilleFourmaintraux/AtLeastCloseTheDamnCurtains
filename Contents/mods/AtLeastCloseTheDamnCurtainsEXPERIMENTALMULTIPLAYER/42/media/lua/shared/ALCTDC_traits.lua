-- =============================================================================
-- ALCTDC_traits.lua   (loaded on client AND server)
-- =============================================================================
-- The sandbox's Activation setting says who gets the mod's features:
--  * Always on (default): every character, as without traits;
--  * Off: nobody;
--  * One trait: characters who took Prepared get every feature;
--  * Two traits: Aware gives the house features (curtains, light, barricades,
--    TV and radio), Ready the supplies (hammer, nails, planks, food, weapon,
--    flashlight, watch, underwear, pencil, house key).
-- The traits are only offered in the mode that uses them. Each has a cost
-- setting (0 = free). The other sandbox settings still say what each feature
-- does and whether it is on.
-- =============================================================================

ALCTDC = ALCTDC or {}
ALCTDC.Traits = ALCTDC.Traits or {}
local T = ALCTDC.Traits

-- Features. House features change the starting house; item features give
-- something to carry.
T.HOUSE_LIST = { "curtains", "light", "windows", "doors", "tv", "radio" }
T.ITEMS_LIST = { "hammer", "nails", "planks", "food", "weapon", "flashlight", "watch", "underwear", "pencil", "key" }
T.ALL_LIST = {}
T.HOUSE, T.ITEMS, T.ALL = {}, {}, {}
for _, f in ipairs(T.HOUSE_LIST) do T.HOUSE[f] = true; T.ALL[f] = true; table.insert(T.ALL_LIST, f) end
for _, f in ipairs(T.ITEMS_LIST) do T.ITEMS[f] = true; T.ALL[f] = true; table.insert(T.ALL_LIST, f) end

-- key: lua key; id: trait id (its icon: ui/Traits/trait_alctdc_<key>.png);
-- sv: sandbox cost setting; ui: translation suffix (UI_trait_ALCTDC_<ui>);
-- cost: default points; mode: the activation mode that offers it.
T.LIST = {
    { key = "prepared", id = "alctdc:alctdc_prepared", sv = "PreparedCost", ui = "Prepared", cost = 3,
      mode = ALCTDC.ACTIVATION_ONE, features = T.ALL_LIST },
    { key = "aware",    id = "alctdc:alctdc_aware",    sv = "AwareCost",    ui = "Aware",    cost = 2,
      mode = ALCTDC.ACTIVATION_TWO, features = T.HOUSE_LIST },
    { key = "ready",    id = "alctdc:alctdc_ready",    sv = "ReadyCost",    ui = "Ready",    cost = 1,
      mode = ALCTDC.ACTIVATION_TWO, features = T.ITEMS_LIST },
}
T.BY_KEY, T.BY_ID = {}, {}
for _, t in ipairs(T.LIST) do
    T.BY_KEY[t.key] = t
    T.BY_ID[t.id] = t
    t.has = {}
    for _, f in ipairs(t.features) do t.has[f] = true end
end

-- Traits of version 1.12.0 (one trait per feature), still registered for the
-- characters who have them (see registries.lua): never offered, no effect.
T.LEGACY = {}
for _, key in ipairs({ "alctdc_secretive", "alctdc_wellprepared", "alctdc_handymanskit", "alctdc_utilitykit", "alctdc_couchpotato", "alctdc_stockpiler", "alctdc_armed", "alctdc_drawncurtains", "alctdc_lightson", "alctdc_boardedwindows", "alctdc_barricadeddoors", "alctdc_hammerlover", "alctdc_nailhoarder", "alctdc_lumberstash", "alctdc_blackoutready", "alctdc_punctual", "alctdc_notetaker", "alctdc_spareunderwear", "alctdc_tvwatcher", "alctdc_radiolistener", "alctdc_negligent", "alctdc_oblivious" }) do
    T.LEGACY["alctdc:" .. key] = true
end

function T.isLegacy(trait)
    if trait == nil then return false end
    local name = tostring(trait)
    if T.LEGACY[name] then return true end
    for id in pairs(T.LEGACY) do
        local ok, res = pcall(function() return CharacterTrait.get(ResourceLocation.of(id)) end)
        if ok and res ~= nil and (res == trait or tostring(res) == name) then return true end
    end
    return false
end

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

function T.activation(cfg)
    local v = cfg and cfg.activation or tonumber(readOption("ActivationMode"))
    return v or ALCTDC.ACTIVATION_ALWAYS
end

-- The points the trait costs (the sandbox holds what the player sees).
function T.cost(t)
    local v = tonumber(readOption(t.sv))
    if v == nil then return t.cost end
    return math.max(0, math.floor(v + 0.5))
end

-- Features that do something with the current sandbox settings.
function T.featureWorks(f, cfg)
    cfg = cfg or ALCTDC.getConfig()
    if f == "curtains" then return cfg.closeCurtains end
    if f == "light" then return cfg.turnOnLight end
    if f == "windows" then return cfg.windowBarricadeMode ~= ALCTDC.WINMODE_NONE end
    if f == "doors" then return cfg.barricadeDoors end
    if f == "hammer" then return cfg.giveHammer end
    if f == "nails" then return cfg.nailsRandom or (cfg.nailsAmount or 0) > 0 end
    if f == "planks" then return cfg.planksRandom or (cfg.planksAmount or 0) > 0 end
    if f == "food" then return cfg.foodAmount ~= ALCTDC.FOODAMT_NONE end
    if f == "weapon" then return (cfg.weaponChoice or 1) > 1 end
    if f == "flashlight" then return cfg.giveFlashlight end
    if f == "watch" then return cfg.giveWatch end
    if f == "underwear" then return cfg.giveUnderwear end
    if f == "pencil" then return cfg.givePencil end
    if f == "key" then return cfg.giveHouseKey end
    return true  -- tv, radio: their channel and volume are always set
end

-- Offered in character creation: the activation mode uses it, and at least one
-- of its features works.
function T.available(t, cfg)
    cfg = cfg or ALCTDC.getConfig()
    if T.activation(cfg) ~= t.mode then return false end
    for _, f in ipairs(t.features) do
        if T.featureWorks(f, cfg) then return true end
    end
    return false
end

-- Features this character gets under the activation mode.
function T.featuresOf(player, cfg)
    local mode = T.activation(cfg)
    if mode == ALCTDC.ACTIVATION_ALWAYS then return T.ALL end
    local set = {}
    if mode == ALCTDC.ACTIVATION_OFF or not player then return set end
    for _, t in ipairs(T.LIST) do
        local trait = T.trait(t.key)
        if t.mode == mode and trait and player:hasTrait(trait) then
            for f in pairs(t.has) do set[f] = true end
        end
    end
    return set
end

-- The sandbox config, narrowed to one set of features.
function T.applyFeatures(cfg, F)
    local c = {}
    for k, v in pairs(cfg) do c[k] = v end
    c.features = F
    c.closeCurtains = F.curtains == true and cfg.closeCurtains
    c.addSheets = c.closeCurtains and cfg.addSheets
    c.turnOnLight = F.light == true and cfg.turnOnLight
    if not F.windows then c.windowBarricadeMode = ALCTDC.WINMODE_NONE end
    c.barricadeDoors = F.doors == true and cfg.barricadeDoors
    c.giveHammer = F.hammer == true and cfg.giveHammer
    -- Barricaded doors always come with a way out.
    c.hammerIfNone = c.barricadeDoors and not c.giveHammer
    if not F.nails then c.nailsRandom, c.nailsAmount = false, 0 end
    if not F.planks then c.planksRandom, c.planksAmount = false, 0 end
    if not F.food then c.foodAmount = ALCTDC.FOODAMT_NONE end
    if not F.weapon then c.weaponChoice = 1 end
    c.giveFlashlight = F.flashlight == true and cfg.giveFlashlight
    c.giveWatch = F.watch == true and cfg.giveWatch
    c.giveUnderwear = F.underwear == true and cfg.giveUnderwear
    c.givePencil = F.pencil == true and cfg.givePencil
    c.giveHouseKey = F.key == true and cfg.giveHouseKey
    c.configureTV = F.tv == true
    c.configureRadio = F.radio == true
    return c
end

return T
