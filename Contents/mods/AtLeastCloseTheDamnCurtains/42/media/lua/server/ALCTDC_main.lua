-- =============================================================================
-- ALCTDC_main.lua   (SERVER)
-- =============================================================================
-- SPAWN-SELECTOR COMPATIBILITY (rewritten based on how the Barricaded Start
-- compatibility patch does it):
--   The reliable signal that the player has truly arrived and the house is ready
--   is NOT "the player stopped moving". It is: the building the player is in has
--   fully STREAMED IN. We detect that the way the patch does:
--     * use getCurrentBuildingDef() (available from the meta-grid), not
--       getCurrentBuilding();
--     * for every RoomDef, require getIsoRoom() to exist AND getSquares() to be
--       non-empty (a room with no IsoRoom / no squares hasn't streamed yet);
--     * require the total square count to hold STEADY for ~1.2s, so we don't
--       start while chunks are still arriving;
--     * a 20s safety timeout so we never wait forever.
--   This works for vanilla spawns and for any spawn-selector mod that teleports
--   the player after the initial spawn.
--
-- We also iterate windows/doors via roomDef:getIsoRoom():getSquares(), which is
-- the canonical, already-streamed square list (no manual rectangle scanning).
-- =============================================================================

ALCTDC = ALCTDC or {}

ALCTDC.STREAM_STABLE_MS = 1200    -- square count must hold steady this long
ALCTDC.STREAM_TIMEOUT_MS = 20000  -- give up waiting after this long

-- Per-player streaming state: { count=, stableSince=, firstCheck= }
ALCTDC.streamState = ALCTDC.streamState or {}

-- ============================ STREAM DETECTION ==============================

-- @return true when the whole building around the player has streamed in.
function ALCTDC.isBuildingStreamedIn(player)
    local buildingDef = player.getCurrentBuildingDef and player:getCurrentBuildingDef() or nil
    if buildingDef == nil then return false end

    local rooms = buildingDef:getRooms()
    if rooms == nil or rooms:size() == 0 then return false end

    local totalSquares = 0
    for i = 0, rooms:size() - 1 do
        local roomDef = rooms:get(i)
        local isoRoom = roomDef and roomDef:getIsoRoom()
        if isoRoom == nil then return false end            -- room not streamed
        local squares = isoRoom:getSquares()
        if squares == nil or squares:size() == 0 then return false end
        totalSquares = totalSquares + squares:size()
    end

    local pnum = player:getPlayerNum()
    local state = ALCTDC.streamState[pnum]
    if state == nil or state.count ~= totalSquares then
        ALCTDC.streamState[pnum] = {
            count = totalSquares,
            stableSince = getTimestampMs(),
            firstCheck = (state and state.firstCheck) or getTimestampMs(),
        }
        return false
    end

    if (getTimestampMs() - state.stableSince) >= ALCTDC.STREAM_STABLE_MS then
        return true
    end

    -- Safety valve: never wait forever.
    if (getTimestampMs() - state.firstCheck) > ALCTDC.STREAM_TIMEOUT_MS then
        ALCTDC.log("Streaming wait timed out; proceeding anyway.")
        return true
    end

    return false
end

-- ============================ CURTAINS / SHEETS =============================

function ALCTDC.closeCurtainObject(curtain, player)
    if not curtain then return false end
    local isOpen = curtain.isCurtainOpen and curtain:isCurtainOpen()
    if isOpen and curtain.ToggleDoor then
        curtain:ToggleDoor(player)
        return true
    end
    return false
end

-- ============================ BARRICADING ==================================

-- How many planks to place on one side, given the config.
local function planksForSide(cfg)
    return cfg.planksMin + ZombRand(cfg.planksMax - cfg.planksMin + 1)
end

local function fillBarricade(barricade, player, n)
    if not barricade then return false end
    for _ = 1, n do
        local plank = instanceItem("Base.Plank")
        if plank then barricade:addPlank(player, plank) end
    end
    if barricade.transmitCompleteItemToClients then
        barricade:transmitCompleteItemToClients()
    end
    return true
end

local function barricadeInterior(obj, player, cfg)
    local n = planksForSide(cfg)
    if n <= 0 then return false end
    local barricade = IsoBarricade.AddBarricadeToObject(obj, player)
    return fillBarricade(barricade, player, n)
end

local function barricadeExterior(obj, player, cfg)
    local n = planksForSide(cfg)
    if n <= 0 then return false end
    IsoBarricade.AddBarricadeToObject(obj, true)
    IsoBarricade.AddBarricadeToObject(obj, false)
    local barricade = IsoBarricade.GetBarricadeOppositeCharacter(obj, player)
    return fillBarricade(barricade, player, n)
end

function ALCTDC.barricadeWindow(window, player, cfg)
    if not window then return false end
    if window.isBarricaded and window:isBarricaded() then return false end
    if window.isBarricadeAllowed and not window:isBarricadeAllowed() then return false end

    local mode = cfg.windowBarricadeMode
    local did = false
    if mode == ALCTDC.WINMODE_INTERIOR then
        did = barricadeInterior(window, player, cfg) or did
    elseif mode == ALCTDC.WINMODE_EXTERIOR then
        did = barricadeExterior(window, player, cfg) or did
    elseif mode == ALCTDC.WINMODE_BOTH then
        did = barricadeInterior(window, player, cfg) or did
        did = barricadeExterior(window, player, cfg) or did
    end
    ALCTDC.removeEmptyBarricades(window)
    return did
end

-- Doors: ALWAYS interior only, so a hammer can free the player.
function ALCTDC.barricadeDoor(door, player, cfg)
    if not door then return false end
    if door.isBarricaded and door:isBarricaded() then return false end
    if door.isBarricadeAllowed and not door:isBarricadeAllowed() then return false end
    local did = barricadeInterior(door, player, cfg)
    ALCTDC.removeEmptyBarricades(door)
    return did
end

-- ============================ PER-OBJECT WORK ==============================

function ALCTDC.processWindow(window, player, cfg)
    if not window then return false end

    -- Sheets/curtains only make sense on windows facing OUTSIDE. In big public
    -- buildings, interior windows (office cubicles, meeting rooms) return
    -- isExterior()==false and are left alone.
    local isExterior = not (window.isExterior) or window:isExterior()

    local did = false
    if cfg.closeCurtains then
        local curtain = window.HasCurtains and window:HasCurtains() or nil
        if curtain then
            -- Closing an existing curtain is harmless anywhere, so we allow it.
            if ALCTDC.closeCurtainObject(curtain, player) then did = true end
        elseif cfg.addSheets and isExterior then
            -- Only ADD a sheet to an exterior window.
            if window.addSheet then
                window:addSheet(player)
                local sheet = window.HasCurtains and window:HasCurtains() or nil
                if sheet then ALCTDC.closeCurtainObject(sheet, player) end
                did = true
            end
        end
    end

    if cfg.windowBarricadeMode ~= ALCTDC.WINMODE_NONE and isExterior then
        -- Ground-floor restriction (barricades only).
        if (not cfg.restrictToFirstFloor) or ALCTDC.isGroundFloor(window) then
            if ALCTDC.barricadeWindow(window, player, cfg) then did = true end
        end
    end

    return did
end

-- True if the object sits on the ground floor (Z == 0).
function ALCTDC.isGroundFloor(obj)
    local sq = obj.getSquare and obj:getSquare() or nil
    if sq then return sq:getZ() == 0 end
    -- If we can't tell, be permissive (treat as ground) rather than skip.
    return true
end

function ALCTDC.processDoor(door, player, cfg)
    if not door then return false end

    -- Only touch doors that lead OUTSIDE. Interior doors (bathroom, bedroom,
    -- closet...) return isExterior()==false and are left alone: barricading them
    -- would trap the player between rooms, and sheeting them makes no sense.
    if door.isExterior and not door:isExterior() then
        return false
    end

    local did = false

    if cfg.closeCurtains and cfg.addSheets then
        local canCurtain = door.canAddCurtain and door:canAddCurtain()
        if canCurtain then
            local existing = door.HasCurtains and door:HasCurtains() or nil
            if existing then
                if door.setCurtainOpen and door.isCurtainOpen and door:isCurtainOpen() then
                    door:setCurtainOpen(false)
                    if door.transmitSetCurtainOpen then door:transmitSetCurtainOpen(false) end
                    did = true
                end
            else
                -- FIX: use the two-argument addSheet(inside, chr). The one-arg
                -- version decides the side from the PLAYER'S position relative to
                -- the door, but at spawn the player stands in one spot and is not
                -- on the right side of every door -- so doors facing away (the
                -- "bottom-left / bottom-right" ones) silently got no sheet. Asking
                -- explicitly for the INSIDE face places the sheet on every glass
                -- door regardless of where the player is standing.
                if door.addSheet then
                    -- pcall guards against the rare door that rejects the inside
                    -- face; we then fall back to the one-arg version.
                    local ok = pcall(function() door:addSheet(true, player) end)
                    if not ok then door:addSheet(player) end
                    if door.setCurtainOpen then
                        door:setCurtainOpen(false)
                        if door.transmitSetCurtainOpen then door:transmitSetCurtainOpen(false) end
                    end
                    did = true
                end
            end
        end
    end

    if cfg.barricadeDoors then
        if (not cfg.restrictToFirstFloor) or ALCTDC.isGroundFloor(door) then
            if ALCTDC.barricadeDoor(door, player, cfg) then did = true end
        end
    end

    return did
end

-- ============================ STARTING SUPPLIES ============================

function ALCTDC.giveSupplies(player, cfg)
    local inv = player:getInventory()
    if not inv then return end

    -- HAMMER (equipped in the primary hand, ready to use).
    if cfg.giveHammer then
        local hammer = instanceItem("Base.Hammer")
        if hammer then
            local frac = ALCTDC.DURABILITY_FRACTIONS[cfg.hammerDurability] or 0.25
            if hammer.getConditionMax and hammer.setCondition then
                local maxCond = hammer:getConditionMax()
                hammer:setCondition(math.max(1, math.floor(maxCond * frac + 0.5)))
            end
            inv:AddItem(hammer)
            -- Equip in the primary hand so it's ready immediately.
            if player.setPrimaryHandItem then
                player:setPrimaryHandItem(hammer)
                if hammer.setEquipped then hammer:setEquipped(true) end
            end
            ALCTDC.log("Gave a hammer (equipped, durability preset " .. tostring(cfg.hammerDurability) .. ").")
        end
    end

    -- Nails: random overrides the fixed amount; amount 0 = give none.
    local nails = cfg.nailsRandom and (ZombRand(9) + 1) or cfg.nailsAmount
    if nails and nails > 0 then
        if inv.AddItems then
            inv:AddItems("Base.Nails", nails)
        else
            for _ = 1, nails do inv:AddItem(instanceItem("Base.Nails")) end
        end
        ALCTDC.log("Gave " .. nails .. " nails.")
    end

    -- Planks: same rule.
    local planks = cfg.planksRandom and (ZombRand(3) + 1) or cfg.planksAmount
    if planks and planks > 0 then
        for _ = 1, planks do
            local plank = instanceItem("Base.Plank")
            if plank then inv:AddItem(plank) end
        end
        ALCTDC.log("Gave " .. planks .. " planks.")
    end

    -- FOOD: a plastic bag containing random canned goods.
    -- Amount = base * preset multiplier, optionally scaled by food scarcity.
    -- If enabled (amount ~= None), the player always gets at least 1 can.
    if cfg.foodAmount and cfg.foodAmount ~= ALCTDC.FOODAMT_NONE then
        local mult = ALCTDC.FOOD_MULTIPLIERS[cfg.foodAmount] or 0.0
        if mult > 0 then
            -- Base count before multipliers.
            local base = 3

            -- Optional dependency on the world's non-perishable food scarcity.
            -- CannedFoodLoot is a rarity enum; higher = more common. We can't
            -- rely on the exact scale across builds, so we normalise it to a
            -- gentle factor around 1.0.
            if cfg.foodDependsOnScarcity then
                local scarcity = SandboxVars.CannedFoodLoot or 3
                -- Map enum (~1..7) to roughly 0.4 .. 1.6.
                local factor = 0.4 + (scarcity * 0.2)
                if factor < 0.2 then factor = 0.2 end
                if factor > 2.0 then factor = 2.0 end
                base = base * factor
            end

            local count = math.floor(base * mult + 0.5)
            if count < 1 then count = 1 end   -- always at least 1 when enabled

            -- Put the cans INSIDE a plastic bag. If the bag can't be made, fall
            -- back to loose cans so the player still gets food.
            local bag = instanceItem("Base.Plasticbag")
            local container = (bag and bag.getInventory) and bag:getInventory() or nil

            local given = 0
            for _ = 1, count do
                local pick = ALCTDC.CANNED_FOODS[ZombRand(#ALCTDC.CANNED_FOODS) + 1]
                local can = instanceItem(pick)
                if can then
                    if container then container:addItem(can) else inv:AddItem(can) end
                    given = given + 1
                else
                    ALCTDC.warn("Unknown food item id '" .. tostring(pick) .. "' (skipped).")
                end
            end
            if bag and container then
                inv:AddItem(bag)
                ALCTDC.log("Gave a plastic bag with " .. given .. " canned food item(s).")
            else
                ALCTDC.log("Gave " .. given .. " canned food item(s) (no bag available).")
            end
        end
    end

    -- WEAPON: a single weapon, with configurable durability, equipped.
    if cfg.weaponChoice and cfg.weaponChoice > 1 then
        local wtype = ALCTDC.WEAPON_ITEMS[cfg.weaponChoice]
        if wtype then
            local weapon = instanceItem(wtype)
            if weapon then
                -- Apply durability preset (skip for the pistol -- guns use a
                -- different condition scale but setCondition still works).
                local frac = ALCTDC.DURABILITY_FRACTIONS[cfg.weaponDurability] or 0.25
                if weapon.getConditionMax and weapon.setCondition then
                    local maxCond = weapon:getConditionMax()
                    weapon:setCondition(math.max(1, math.floor(maxCond * frac + 0.5)))
                end
                inv:AddItem(weapon)

                -- If it's the pistol, load it so it's ready to fire.
                if cfg.weaponChoice == ALCTDC.WEAPON_PISTOL_INDEX then
                    ALCTDC.loadPistol(weapon)
                end

                -- Equip it (two-handed weapons occupy both hands automatically).
                if player.setPrimaryHandItem then
                    player:setPrimaryHandItem(weapon)
                    if weapon.setEquipped then weapon:setEquipped(true) end
                    if weapon.isTwoHandWeapon and weapon:isTwoHandWeapon()
                       and player.setSecondaryHandItem then
                        player:setSecondaryHandItem(weapon)
                    end
                end
                ALCTDC.log("Gave weapon: " .. wtype .. " (equipped).")
            else
                ALCTDC.warn("Unknown weapon item id '" .. tostring(wtype) .. "' (skipped).")
            end
        end
    end

    -- Small extras.
    if cfg.givePencil then
        local pencil = instanceItem("Base.Pencil")
        if pencil then inv:AddItem(pencil); ALCTDC.log("Gave a pencil.")
        else ALCTDC.warn("Unknown item id 'Base.Pencil' (skipped).") end
    end
    if cfg.giveWatch then
        local watch = instanceItem("Base.WristWatch_Right_DigitalBlack")
        if watch then inv:AddItem(watch); ALCTDC.log("Gave a watch.")
        else ALCTDC.warn("Unknown item id 'Base.WristWatch_Right_DigitalBlack' (skipped).") end
    end
    if cfg.giveFlashlight then
        local torch = instanceItem("Base.HandTorch")
        if torch then inv:AddItem(torch); ALCTDC.log("Gave a flashlight.")
        else ALCTDC.warn("Unknown item id 'Base.HandTorch' (skipped).") end
    end
end

-- Load the pistol's magazine and chamber a round so it can fire immediately.
function ALCTDC.loadPistol(pistol)
    if not pistol then return end
    -- Fill the internal magazine to capacity and chamber a round. The exact
    -- API varies; we use the common HandWeapon fields with guards.
    pcall(function()
        if pistol.setMaxAmmo and pistol.getMaxAmmo then
            pistol:setCurrentAmmoCount(pistol:getMaxAmmo())
        elseif pistol.setCurrentAmmoCount then
            pistol:setCurrentAmmoCount(15)
        end
        if pistol.setRoundChambered then pistol:setRoundChambered(true) end
        if pistol.setJammed then pistol:setJammed(false) end
    end)
    ALCTDC.log("Loaded the pistol.")
end

-- ============================ LIGHTS =======================================

-- Turn on the light switch(es) in the player's room; fall back to the whole
-- building if we can't resolve the room. Wrapped in pcall because the light
-- switch API is finicky and varies between builds.
function ALCTDC.turnOnLights(player, buildingDef)
    local function activateSwitch(sw)
        if not sw then return end
        pcall(function()
            -- A switch is "on" when active. Only toggle if currently off.
            local isActive = sw.getActivated and sw:getActivated()
            if isActive == nil and sw.isActivated then isActive = sw:isActivated() end
            if isActive == false then
                if sw.toggle then sw:toggle()
                elseif sw.setActivated then sw:setActivated(true) end
            elseif isActive == nil then
                -- State unknown: try setActivated(true) as a safe best-effort.
                if sw.setActivated then sw:setActivated(true) end
            end
        end)
    end

    -- Preferred: just the player's current room.
    local sq = player:getCurrentSquare()
    local room = sq and sq.getRoom and sq:getRoom() or nil
    local switched = false
    if room and room.getLightSwitches then
        local list = room:getLightSwitches()
        if list and list:size() > 0 then
            for i = 0, list:size() - 1 do
                activateSwitch(list:get(i))
                switched = true
            end
        end
    end
    if switched then
        ALCTDC.log("Turned on the light(s) in the spawn room.")
        return
    end

    -- Fallback: every switch in every room of the building.
    if buildingDef and buildingDef.getRooms then
        local rooms = buildingDef:getRooms()
        local any = false
        for i = 0, rooms:size() - 1 do
            local rdef = rooms:get(i)
            local iroom = rdef and rdef:getIsoRoom()
            if iroom and iroom.getLightSwitches then
                local list = iroom:getLightSwitches()
                if list then
                    for j = 0, list:size() - 1 do
                        activateSwitch(list:get(j))
                        any = true
                    end
                end
            end
        end
        ALCTDC.log(any and "Turned on all light(s) in the building (fallback)."
                       or "No light switches found to turn on.")
    end
end

-- ============================ TV / RADIO ===================================

-- Apply a preset channel + volume + on/off to one device (TV or radio).
local function applyDevice(deviceData, isTV, cfg)
    if not deviceData then return end
    pcall(function()
        local chanTable = isTV and ALCTDC.TV_CHANNELS or ALCTDC.RADIO_CHANNELS
        local chanPreset = isTV and cfg.tvChannel or cfg.radioChannel
        local volPreset  = isTV and cfg.tvVolume or cfg.radioVolume
        local turnOn     = isTV and cfg.tvOn or cfg.radioOn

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
    local count = 0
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
                            -- A TV/radio object exposes getDeviceData().
                            if o and o.getDeviceData then
                                local dd = o:getDeviceData()
                                if dd then
                                    -- getIsTelevision() distinguishes TV vs radio.
                                    local isTV = dd.getIsTelevision and dd:getIsTelevision()
                                    applyDevice(dd, isTV == true, cfg)
                                    count = count + 1
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    ALCTDC.log("Configured " .. count .. " TV/radio device(s).")
end

-- ============================ MAIN APPLY ===================================

function ALCTDC.applyToStartingHouse(player)
    if not player then return end
    local cfg = ALCTDC.getConfig()

    local buildingDef = player.getCurrentBuildingDef and player:getCurrentBuildingDef() or nil
    if not buildingDef then
        ALCTDC.log("No building def; nothing to do.")
        return
    end

    local rooms = buildingDef:getRooms()
    if not rooms then ALCTDC.log("Building def has no rooms; aborting."); return end

    -- Collect windows/doors from every room's squares.
    --
    -- IMPORTANT (isometric tile quirk): a window/door does NOT live on both of
    -- the squares it separates. In PZ, a wall object is stored on the square to
    -- its SOUTH/EAST as the NORTH/WEST edge of that square. So iterating only a
    -- room's own squares catches the north/west openings but misses south/east
    -- ones. To be thorough (and to catch doors on squares that belong to no
    -- RoomDef, e.g. a hallway edge), we inspect ALL 8 neighbours of each room
    -- square plus the square itself. De-duplication by object identity means a
    -- shared edge is never processed twice, and isExterior() filtering keeps us
    -- from touching interior doors regardless.
    local cell = getCell()
    local seen = {}          -- object -> true, dedup
    local windows, doors = {}, {}

    -- The building we're allowed to touch (BuildingDef of the player's house).
    local myBuildingDef = buildingDef

    -- True if this barricade-able object belongs to our building (either of the
    -- two squares it sits between is in our building). Prevents boarding up a
    -- neighbour's house when buildings are adjacent.
    local function belongsToMyBuilding(o)
        local function sqBuildingDef(sq)
            if not sq then return nil end
            local b = sq:getBuilding()
            return b and b:getDef() or nil
        end
        local a = o.getSquare and o:getSquare() or nil
        local b = o.getOppositeSquare and o:getOppositeSquare() or nil
        return sqBuildingDef(a) == myBuildingDef or sqBuildingDef(b) == myBuildingDef
    end

    local function consider(sq)
        if not sq then return end
        local objects = sq:getObjects()
        if not objects then return end
        for k = 0, objects:size() - 1 do
            local o = objects:get(k)
            if o and not seen[o] then
                if instanceof(o, "IsoWindow") then
                    seen[o] = true
                    if belongsToMyBuilding(o) then table.insert(windows, o) end
                elseif instanceof(o, "IsoDoor") then
                    seen[o] = true
                    if belongsToMyBuilding(o) then table.insert(doors, o) end
                end
            end
        end
    end

    for i = 0, rooms:size() - 1 do
        local roomDef = rooms:get(i)
        local isoRoom = roomDef and roomDef:getIsoRoom()
        if isoRoom then
            local squares = isoRoom:getSquares()
            if squares then
                for s = 0, squares:size() - 1 do
                    local sq = squares:get(s)
                    if sq then
                        consider(sq)
                        if cell then
                            local x, y, z = sq:getX(), sq:getY(), sq:getZ()
                            -- East + south neighbours catch the bottom-side openings.
                            consider(cell:getGridSquare(x + 1, y, z))
                            consider(cell:getGridSquare(x, y + 1, z))
                        end
                    end
                end
            end
        end
    end

    ALCTDC.log("Found " .. #windows .. " window(s) and " .. #doors .. " door(s).")

    local changed = 0
    for _, w in ipairs(windows) do
        if ALCTDC.processWindow(w, player, cfg) then changed = changed + 1 end
    end
    for _, d in ipairs(doors) do
        if ALCTDC.processDoor(d, player, cfg) then changed = changed + 1 end
    end

    if cfg.turnOnLight then
        ALCTDC.turnOnLights(player, buildingDef)
    end

    ALCTDC.configureDevices(player, buildingDef, cfg)

    ALCTDC.giveSupplies(player, cfg)

    ALCTDC.log("Done. " .. changed .. " object(s) modified.")
end

-- ============================ ROBUST TRIGGER ==============================
-- Drive the "wait for the building to stream in" loop from OnPlayerUpdate, the
-- same event the compatibility patch uses. Runs once per character.

-- Per-save character counter (survives death), keyed per player slot.
local function registerCharacter(player)
    local key = "sp" .. tostring(player:getPlayerNum())
    if isClient() or isServer() then
        local u = player:getUsername()
        if u and u ~= "" then key = u end
    end
    local data = ModData.getOrCreate("ALCTDC_Characters")
    data[key] = (data[key] or 0) + 1
    return data[key]
end

-- Vanilla only clears zombies around the FIRST spawn of a save.
ALCTDC.ZOMBIE_CLEAR_MAX_HOURS = 1

function ALCTDC.removeZombiesInBuilding(buildingDef)
    local list = getCell():getZombieList()
    local inside = {}
    for i = 0, list:size() - 1 do
        local z = list:get(i)
        local sq = z and z:getCurrentSquare()
        local b = sq and sq:getBuilding()
        if b and b:getDef() == buildingDef then table.insert(inside, z) end
    end
    for _, z in ipairs(inside) do
        z:removeFromWorld()
        z:removeFromSquare()
    end
    return #inside
end

function ALCTDC.tick(player)
    if not player then return end

    local md = player:getModData()
    -- Counted once per character; characters from before 1.10.1 are counted on first load.
    if md.ALCTDC_charIndex == nil then
        md.ALCTDC_charIndex = registerCharacter(player)
        if not md.ALCTDC_done then
            local cfg = ALCTDC.getConfig()
            md.ALCTDC_skipSetup = not ALCTDC.isEnabledForCharacter(cfg.enabledFor, md.ALCTDC_charIndex)
            local clearZombies = cfg.removeZombiesOnRespawn and md.ALCTDC_charIndex >= 2
            if md.ALCTDC_skipSetup and not clearZombies then
                md.ALCTDC_done = true
                ALCTDC.log("Character #" .. md.ALCTDC_charIndex .. " excluded by sandbox setting; skipping.")
            end
        end
    end
    if md.ALCTDC_done then return end

    -- Wait until the player is inside a building AND it has fully streamed in.
    if not ALCTDC.isBuildingStreamedIn(player) then return end

    local cfg = ALCTDC.getConfig()
    local buildingDef = player:getCurrentBuildingDef()
    -- Only right after a respawn, so walking into a house later can't clear it.
    if cfg.removeZombiesOnRespawn and md.ALCTDC_charIndex >= 2 and buildingDef
       and player:getHoursSurvived() < ALCTDC.ZOMBIE_CLEAR_MAX_HOURS then
        local n = ALCTDC.removeZombiesInBuilding(buildingDef)
        ALCTDC.log("Removed " .. n .. " zombie(s) from the respawn building.")
    end

    if md.ALCTDC_skipSetup then
        ALCTDC.log("Character #" .. md.ALCTDC_charIndex .. " excluded by sandbox setting; skipping setup.")
    else
        ALCTDC.applyToStartingHouse(player)
        ALCTDC.log("Starting-house setup done.")
    end
    md.ALCTDC_done = true
    ALCTDC.streamState[player:getPlayerNum()] = nil
end

Events.OnPlayerUpdate.Add(ALCTDC.tick)

return ALCTDC
