-- =============================================================================
-- ALCTDC_server.lua   (SERVER)
-- =============================================================================
-- All authoritative world changes live here. The client decides when to act and
-- sends a ClientCommand (see ALCTDC_client.lua); in singleplayer it calls the
-- same handler directly.
-- =============================================================================

ALCTDC = ALCTDC or {}

-- ============================ INVENTORY SYNC ===============================
-- On a dedicated server, items added to a player's inventory stay server-side
-- until the next login unless the client is told. These helpers add the item
-- AND send it, the same way vanilla server code does.

local function giveItem(inv, item)
    if not item then return nil end
    inv:AddItem(item)
    if isServer() then sendAddItemToContainer(inv, item) end
    return item
end

local function syncHands(player)
    if isServer() then sendEquip(player) end
end

-- True when nothing is worn at this body location, nor at one that excludes it.
local function locationFree(player, location)
    local ok, free = pcall(function()
        local worn = player:getWornItems()
        local group = worn:getBodyLocationGroup()
        for i = 0, worn:size() - 1 do
            local other = worn:get(i):getLocation()
            if other == location or group:isExclusive(location, other) then return false end
        end
        return true
    end)
    return ok and free == true
end

-- Wears an item already in the inventory. False if its place is taken.
local function wear(player, item)
    local location = item and item.getBodyLocation and item:getBodyLocation() or nil
    if not location or not locationFree(player, location) then return false end
    player:setWornItem(location, item)
    if isServer() then pcall(sendClothing, player, location, item) end
    pcall(triggerEvent, "OnClothingUpdated", player)
    return true
end

-- Gives the first of these items whose place is free and wears it; if none is
-- free, the first one goes in the inventory.
local function giveWorn(player, fullTypes)
    local inv = player:getInventory()
    for _, fullType in ipairs(fullTypes) do
        local item = instanceItem(fullType)
        if item then
            local location = item:getBodyLocation()
            if location and locationFree(player, location) then
                giveItem(inv, item)
                wear(player, item)
                return item
            end
        else
            ALCTDC.warn("Unknown item id '" .. tostring(fullType) .. "' (skipped).")
        end
    end
    local item = instanceItem(fullTypes[1])
    if item then giveItem(inv, item) end
    return item
end
ALCTDC.giveWorn = giveWorn

-- Vanilla addSheet() takes a Sheet from the character's inventory. In
-- singleplayer it silently skips when there is none, but on a server it tries
-- to send the removal of a missing item and logs an error. So on a server we
-- hand the player a sheet first and let addSheet() consume it (both changes
-- are sent), and take it back if addSheet() did not use it.
local function withSheet(player, fn)
    if not isServer() then fn(); return end
    local inv = player:getInventory()
    local sheet = inv and giveItem(inv, instanceItem("Base.Sheet")) or nil
    fn()
    if sheet and inv:contains(sheet) then
        inv:Remove(sheet)
        sendRemoveItemFromContainer(inv, sheet)
    end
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

local function fillBarricade(barricade, player, n, opening)
    if not barricade then return false end
    for _ = 1, n do
        local plank = instanceItem("Base.Plank")
        if plank then barricade:addPlank(player, plank) end
    end
    ALCTDC.fitBarricadeBeforeSend(barricade, opening)
    if barricade.transmitCompleteItemToClients then
        barricade:transmitCompleteItemToClients()
    end
    return true
end

-- Which side of a window/door to barricade: true = its opposite square,
-- false = its own square, nil = can't tell. Decided from the rooms (the inside
-- has one, the outside doesn't), so it doesn't depend on where the player
-- stands (the admin menu can target a house the player is not in).
local function sideFlag(obj, outside)
    local a = obj.getSquare and obj:getSquare() or nil
    local b = obj.getOppositeSquare and obj:getOppositeSquare() or nil
    if not a or not b then return nil end
    local ra, rb = a:getRoom() ~= nil, b:getRoom() ~= nil
    if ra == rb then return nil end
    -- Inside = the side with a room.
    local insideIsOpposite = rb
    if outside then return not insideIsOpposite end
    return insideIsOpposite
end

-- Only ONE barricade object is created, the one that gets planks. Creating
-- both sides and deleting the empty one is not safe on a server: the empty
-- one was never sent to clients, so deleting it (sent by object index) made
-- clients delete another object on that square instead, e.g. a curtain.
local function barricadeSide(obj, player, cfg, outside)
    local n = planksForSide(cfg)
    if n <= 0 then return false end
    local flag = sideFlag(obj, outside)
    local barricade
    if flag ~= nil then
        barricade = IsoBarricade.AddBarricadeToObject(obj, flag)
    elseif outside then
        -- Fallback: the side away from the player (who is normally inside).
        local same = obj.getSquare and obj:getSquare() or nil
        local px, py = player:getX(), player:getY()
        local away
        if obj:isNorth() then away = same and py < same:getY() or false
        else away = same and px < same:getX() or false end
        barricade = IsoBarricade.AddBarricadeToObject(obj, not away)
    else
        barricade = IsoBarricade.AddBarricadeToObject(obj, player)
    end
    return fillBarricade(barricade, player, n, obj)
end

local function barricadeInterior(obj, player, cfg) return barricadeSide(obj, player, cfg, false) end
local function barricadeExterior(obj, player, cfg) return barricadeSide(obj, player, cfg, true) end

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
    if did then ALCTDC.fitBarricadeAfter(window) end
    return did
end

-- Doors: ALWAYS interior only, so a hammer can free the player.
function ALCTDC.barricadeDoor(door, player, cfg)
    if not door then return false end
    if door.isBarricaded and door:isBarricaded() then return false end
    if door.isBarricadeAllowed and not door:isBarricadeAllowed() then return false end
    -- An open door would get planks floating where the closed door should be,
    -- and could then be neither closed nor freed. Close it first (vanilla closes
    -- doors server-side too); if it stays open, leave it unbarricaded.
    if door.IsOpen and door:IsOpen() then
        pcall(function() door:ToggleDoor(player) end)
        if door:IsOpen() then
            return false
        end
    end
    local did = barricadeInterior(door, player, cfg)
    ALCTDC.removeEmptyBarricades(door)
    if did then ALCTDC.fitBarricadeAfter(door) end
    return did
end

-- ============================ MOD COMPATIBILITY ============================

-- Fitted Sheets (Workshop 3794207681) swaps a vanilla sheet on a big window
-- for its fitted sprite, but only for sheets hung by the player's add-sheet
-- action or found when a building streams in. Ours are hung directly, so we
-- ask it to swap them right away. It keeps the sheet's side and closed state,
-- and syncs clients itself. No-op without the mod or on a small window.
function ALCTDC.fitSheet(window)
    local FT = FittedSheets
    if FT and FT.reskinWindowSheets then
        local ok, err = pcall(FT.reskinWindowSheets, window)
        if not ok then ALCTDC.warn("Fitted Sheets re-skin failed: " .. tostring(err)) end
    end
end

-- Fitted Barricades (Workshop 3795414660) redraws barricades with sprites
-- sized to the opening. Its own build recipe also puts a near-side barricade
-- right after its window/door in the square's object list (render order),
-- before sending it; we do the same. Clients pick the barricade up when it
-- arrives; in singleplayer its client file only finds barricades by itself
-- for windows, so we hand it ours (doors included). No-op without the mod.
function ALCTDC.fitBarricadeBeforeSend(barricade, opening)
    local FB = FittedBarricades
    if not (FB and FB.orderLayers and FB.layers and opening) then return end
    local ok, err = pcall(function()
        FB.orderLayers(barricade:getSquare(), opening, FB.layers(barricade:getSquare(), barricade:getDir()))
    end)
    if not ok then ALCTDC.warn("Fitted Barricades ordering failed: " .. tostring(err)) end
end

function ALCTDC.fitBarricadeAfter(opening)
    local FB = FittedBarricades
    if FB and FB.trackOpening and not isServer() then
        pcall(FB.trackOpening, opening)
    end
end

-- ============================ PER-OBJECT WORK ==============================

-- True if a window/door separates the inside from the outside. Vanilla
-- isExterior() needs the outer square flagged "exterior", which a covered
-- porch or an overhang is not, so such doors were treated as interior and
-- skipped. Fallback: a room on one side and no room on the other.
function ALCTDC.opensToOutside(o)
    if o.isExterior and o:isExterior() then return true end
    local a = o.getSquare and o:getSquare() or nil
    local b = o.getOppositeSquare and o:getOppositeSquare() or nil
    if not a or not b then return false end
    return (a:getRoom() ~= nil) ~= (b:getRoom() ~= nil)
end

function ALCTDC.processWindow(window, player, cfg)
    if not window then return false end

    -- Sheets/curtains only make sense on windows facing OUTSIDE. In big public
    -- buildings, interior windows (office cubicles, meeting rooms) return
    -- isExterior()==false and are left alone.
    local isExterior = ALCTDC.opensToOutside(window)

    local did = false
    if cfg.closeCurtains then
        local curtain = window.HasCurtains and window:HasCurtains() or nil
        if curtain then
            -- Closing an existing curtain is harmless anywhere, so we allow it.
            if ALCTDC.closeCurtainObject(curtain, player) then did = true end
        elseif cfg.addSheets and isExterior then
            -- Only ADD a sheet to an exterior window.
            if window.addSheet then
                withSheet(player, function() window:addSheet(player) end)
                local sheet = window.HasCurtains and window:HasCurtains() or nil
                if sheet then ALCTDC.closeCurtainObject(sheet, player) end
                ALCTDC.fitSheet(window)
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
    if not ALCTDC.opensToOutside(door) then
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
                -- addSheet(inside, chr): "inside" means the door's OWN square,
                -- not the building's inside, and the one-arg version picks the
                -- side from where the player stands. Ask for the room's side.
                if door.addSheet then
                    local roomOpposite = sideFlag(door, false)
                    local onOwnSquare = true
                    if roomOpposite ~= nil then onOwnSquare = not roomOpposite end
                    withSheet(player, function()
                        local ok = pcall(function() door:addSheet(onOwnSquare, player) end)
                        if not ok then door:addSheet(player) end
                    end)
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

    -- HAMMER (equipped in the primary hand, ready to use). Barricaded doors
    -- come with one when the character has none.
    local giveHammer = cfg.giveHammer
    local hammerDurability = cfg.hammerDurability
    if not giveHammer and cfg.hammerIfNone then
        local ok, has = pcall(function() return inv:containsTypeRecurse("Hammer") end)
        giveHammer = not (ok and has)
        hammerDurability = cfg.doorsHammerDurability or hammerDurability
    end
    if giveHammer then
        local hammer = instanceItem("Base.Hammer")
        if hammer then
            local frac = ALCTDC.DURABILITY_FRACTIONS[hammerDurability] or 0.25
            if hammer.getConditionMax and hammer.setCondition then
                local maxCond = hammer:getConditionMax()
                hammer:setCondition(math.max(1, math.floor(maxCond * frac + 0.5)))
            end
            giveItem(inv, hammer)
            -- Equip in the primary hand so it's ready immediately.
            if player.setPrimaryHandItem then
                player:setPrimaryHandItem(hammer)
                if hammer.setEquipped then hammer:setEquipped(true) end
                syncHands(player)
            end
        end
    end

    -- Nails: random overrides the fixed amount; amount 0 = give none.
    local nails = cfg.nailsRandom and (ZombRand(9) + 1) or cfg.nailsAmount
    if nails and nails > 0 then
        for _ = 1, nails do giveItem(inv, instanceItem("Base.Nails")) end
    end

    -- Planks: same rule.
    local planks = cfg.planksRandom and (ZombRand(3) + 1) or cfg.planksAmount
    if planks and planks > 0 then
        for _ = 1, planks do
            local plank = instanceItem("Base.Plank")
            giveItem(inv, plank)
        end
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
                    if container then container:AddItem(can) else giveItem(inv, can) end
                    given = given + 1
                else
                    ALCTDC.warn("Unknown food item id '" .. tostring(pick) .. "' (skipped).")
                end
            end
            if bag and container then giveItem(inv, bag) end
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
                -- If it's the pistol, load it before it is sent to the client.
                if cfg.weaponChoice == ALCTDC.WEAPON_PISTOL_INDEX then
                    ALCTDC.loadPistol(weapon)
                end
                giveItem(inv, weapon)

                -- Equip it (two-handed weapons occupy both hands automatically).
                if player.setPrimaryHandItem then
                    player:setPrimaryHandItem(weapon)
                    if weapon.setEquipped then weapon:setEquipped(true) end
                    if weapon.isTwoHandWeapon and weapon:isTwoHandWeapon()
                       and player.setSecondaryHandItem then
                        player:setSecondaryHandItem(weapon)
                    end
                    syncHands(player)
                end
            else
                ALCTDC.warn("Unknown weapon item id '" .. tostring(wtype) .. "' (skipped).")
            end
        end
    end

    -- Small extras.
    if cfg.givePencil then
        local pencil = instanceItem("Base.Pencil")
        if pencil then giveItem(inv, pencil)
        else ALCTDC.warn("Unknown item id 'Base.Pencil' (skipped).") end
    end
    if cfg.giveWatch then
        -- Worn on the right wrist, else the left, else in the inventory.
        giveWorn(player, { "Base.WristWatch_Right_DigitalBlack", "Base.WristWatch_Left_DigitalBlack" })
    end
    if cfg.giveUnderwear then
        giveWorn(player, { "Base.Boxers_Silk_Black" })
        if player.isFemale and player:isFemale() then giveWorn(player, { "Base.Bra_Straps_Black" }) end
    end
    if cfg.giveFlashlight then
        local torch = instanceItem("Base.HandTorch")
        if torch then giveItem(inv, torch)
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
end

-- ============================ LIGHTS =======================================

-- Turn on the light switch(es) in the player's room; fall back to the whole
-- building if we can't resolve the room. Wrapped in pcall because the light
-- switch API is finicky and varies between builds.
function ALCTDC.turnOnLights(player, buildingDef, sq, wholeBuilding)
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
    sq = sq or player:getCurrentSquare()
    local room = (not wholeBuilding) and sq and sq.getRoom and sq:getRoom() or nil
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
    if switched then return end

    -- Fallback: every switch in every room of the building.
    if buildingDef and buildingDef.getRooms then
        local rooms = buildingDef:getRooms()
        for i = 0, rooms:size() - 1 do
            local rdef = rooms:get(i)
            local iroom = rdef and rdef:getIsoRoom()
            if iroom and iroom.getLightSwitches then
                local list = iroom:getLightSwitches()
                if list then
                    for j = 0, list:size() - 1 do
                        activateSwitch(list:get(j))
                    end
                end
            end
        end
    end
end

-- ============================ MAIN APPLY ===================================

-- Supplies are only given when opts.giveSupplies is set (spawn, not the admin re-run).
function ALCTDC.applyToBuilding(player, buildingDef, opts)
    if not player or not buildingDef then return end
    opts = opts or {}
    local cfg = ALCTDC.getConfigFor(player, { admin = not opts.giveSupplies })

    local rooms = buildingDef:getRooms()
    if not rooms then return end

    -- Collect the windows/doors of every room. A wall object lives on ONE of
    -- the two squares it separates: the square to its south/east holds it as
    -- its north/west edge. So a room's own squares give its north/west
    -- openings, and their east and south neighbours give the south/east ones.
    -- Objects are de-duplicated by identity.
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

    local changed = 0
    for _, w in ipairs(windows) do
        if ALCTDC.processWindow(w, player, cfg) then changed = changed + 1 end
    end
    for _, d in ipairs(doors) do
        if ALCTDC.processDoor(d, player, cfg) then changed = changed + 1 end
    end

    if cfg.turnOnLight then
        ALCTDC.turnOnLights(player, buildingDef, opts.square, cfg.allLights)
    end

    -- TV/radio state only reaches other players when a CLIENT changes it
    -- (DeviceData sends its packet from the client side only), so on a server
    -- we ask the player's client to do it, as vanilla's radio action does.
    if isServer() then
        local tsq = opts.square or player:getCurrentSquare()
        sendServerCommand(player, "ALCTDC", "configureDevices",
            { x = tsq and tsq:getX(), y = tsq and tsq:getY(), z = tsq and tsq:getZ(), admin = not opts.giveSupplies })
    else
        ALCTDC.configureDevices(player, buildingDef, cfg)
    end

    if opts.giveSupplies then
        if cfg.negligent then ALCTDC.stripNegligent(player) end
        ALCTDC.giveSupplies(player, cfg)
        if cfg.oblivious then ALCTDC.applyOblivious(player, windows, doors) end
    end

    ALCTDC.log((opts.giveSupplies and "Starting house" or "Building") .. " of " .. tostring(player:getUsername())
        .. ": " .. #windows .. " window(s), " .. #doors .. " door(s), " .. changed .. " changed.")
end

-- ============================ CHARACTERS / ZOMBIES =========================

-- Per-save character counter (survives death), keyed per player slot or username.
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

local function syncModData(player)
    if isServer() and player.transmitModData then player:transmitModData() end
end

-- Counted once per character; characters from before 1.10.1 are counted on first load.
function ALCTDC.ensureRegistered(player)
    local md = player:getModData()
    if md.ALCTDC_charIndex ~= nil then return end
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
    syncModData(player)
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

-- ============================ NEGLIGENT TRAIT ==============================

-- Keys stay: the starting house is often locked.
local function isKey(item)
    if instanceof(item, "Key") then return true end
    local t = item.getType and item:getType() or ""
    return string.find(t, "KeyRing", 1, true) ~= nil
end

-- Starting house only: nothing in the hands, nothing worn, nothing carried
-- (the vanilla starter kit included) but the keys, then a pair of boxers
-- (and a bra for a woman).
function ALCTDC.stripNegligent(player)
    local inv = player:getInventory()
    if not inv then return end
    player:setPrimaryHandItem(nil)
    player:setSecondaryHandItem(nil)
    syncHands(player)

    local worn = {}
    pcall(function()
        local list = player:getWornItems()
        for i = 0, list:size() - 1 do table.insert(worn, list:get(i):getItem()) end
    end)
    for _, item in ipairs(worn) do
        if not isKey(item) then
            local location = item:getBodyLocation()
            player:removeWornItem(item)
            if isServer() and location then pcall(sendClothing, player, location, nil) end
        end
    end

    local carried = {}
    local items = inv:getItems()
    for i = 0, items:size() - 1 do table.insert(carried, items:get(i)) end
    local removed = 0
    for _, item in ipairs(carried) do
        if not isKey(item) then
            inv:Remove(item)
            if isServer() then sendRemoveItemFromContainer(inv, item) end
            removed = removed + 1
        end
    end
    pcall(triggerEvent, "OnClothingUpdated", player)
    if isServer() then pcall(syncVisuals, player) end
    giveWorn(player, { "Base.Boxers_Silk_Black" })
    if player.isFemale and player:isFemale() then giveWorn(player, { "Base.Bra_Straps_Black" }) end
    ALCTDC.log("Negligent: removed " .. removed .. " item(s) from " .. tostring(player:getUsername()) .. ".")
end

-- ============================ OBLIVIOUS TRAIT ==============================

-- How far the arrival shout carries (about vanilla's own shout).
ALCTDC.SHOUT_RADIUS = 40
ALCTDC.SHOUT_VOLUME = 100

local function openWindow(window, player)
    if window:isBarricaded() then return end
    local curtain = window:HasCurtains()
    if curtain and curtain.isCurtainOpen and not curtain:isCurtainOpen() then curtain:ToggleDoor(player) end
    if window:IsOpen() or window:isSmashed() or window:isPermaLocked() then return end
    -- Most starting-house windows are locked: unlock first, as the trait means.
    if window:isLocked() then window:setIsLocked(false) end
    window:ToggleWindow(player)
end

local function openDoor(door, player)
    if door:isBarricaded() then return end
    if door:HasCurtains() and not door:isCurtainOpen() then
        door:setCurtainOpen(true)
        door:transmitSetCurtainOpen(true)
    end
    if door:IsOpen() then return end
    -- Outside doors are usually locked (by key): unlock first.
    if door:isLockedByKey() then door:setLockedByKey(false) end
    if door:isLocked() then door:setIsLocked(false) end
    door:ToggleDoor(player)
end

-- Starting house only. Opens the outside windows and every door, never removes a
-- barricade, then shouts (a real noise that draws zombies in).
function ALCTDC.applyOblivious(player, windows, doors)
    local barricaded = false
    for _, w in ipairs(windows) do
        if ALCTDC.opensToOutside(w) then
            if w:isBarricaded() then barricaded = true end
            pcall(openWindow, w, player)
        end
    end
    -- Every door of the house, the inside ones too.
    for _, d in ipairs(doors) do
        if ALCTDC.opensToOutside(d) and d:isBarricaded() then barricaded = true end
        pcall(openDoor, d, player)
    end
    local key = barricaded and "UI_ALCTDC_Shout_Cramped" or "UI_ALCTDC_Shout_LetsGo"
    addSound(player, math.floor(player:getX()), math.floor(player:getY()), math.floor(player:getZ()),
        ALCTDC.SHOUT_RADIUS, ALCTDC.SHOUT_VOLUME)
    if isServer() then
        sendServerCommand(player, "ALCTDC", "traitShout", { key = key })
    else
        player:SayShout(getText(key))
    end
end

-- ============================ CLIENT COMMANDS ==============================

ALCTDC.MAX_START_RETRIES = 5

local function applyStartingHouse(player)
    ALCTDC.ensureRegistered(player)
    local md = player:getModData()
    if md.ALCTDC_done then return end

    local buildingDef = player.getCurrentBuildingDef and player:getCurrentBuildingDef() or nil
    if buildingDef then
        local cfg = ALCTDC.getConfig()
        -- Only right after a respawn, so walking into a house later can't clear it.
        if cfg.removeZombiesOnRespawn and md.ALCTDC_charIndex >= 2
           and player:getHoursSurvived() < ALCTDC.ZOMBIE_CLEAR_MAX_HOURS then
            local n = ALCTDC.removeZombiesInBuilding(buildingDef)
            if n > 0 then ALCTDC.log("Removed " .. n .. " zombie(s) from the respawn building.") end
        end
        if md.ALCTDC_skipSetup then
            ALCTDC.log("Character #" .. md.ALCTDC_charIndex .. " excluded by sandbox setting; skipping setup.")
        else
            ALCTDC.applyToBuilding(player, buildingDef, { giveSupplies = true })
        end
    else
        -- The client only asks once IT sees the player in a streamed-in
        -- building, so the server not seeing one usually means the position
        -- has not caught up yet (e.g. right after a spawn-selector teleport).
        -- Ask the client to try again a few times before giving up.
        md.ALCTDC_retries = (md.ALCTDC_retries or 0) + 1
        if isServer() and md.ALCTDC_retries <= ALCTDC.MAX_START_RETRIES then
            sendServerCommand(player, "ALCTDC", "retryStart", {})
            return
        end
    end
    md.ALCTDC_done = true
    syncModData(player)
end

ALCTDC.MAX_CLEAN_SQUARES = 16

local function removeInvisibleBarricades(player, args)
    local cell = getCell()
    local radius = math.min(math.max(tonumber(args.radius) or 1, 0), 1)
    local removed = 0
    local squares = type(args.squares) == "table" and args.squares or {}
    for i = 1, math.min(#squares, ALCTDC.MAX_CLEAN_SQUARES) do
        local p = squares[i]
        local sq = type(p) == "table" and cell and cell:getGridSquare(tonumber(p[1]) or 0, tonumber(p[2]) or 0, tonumber(p[3]) or 0)
        removed = removed + ALCTDC.removeEmptyBarricadesAround(sq, radius)
    end
    if removed > 0 then
        ALCTDC.log("Removed " .. removed .. " invisible barricade(s) for " .. tostring(player:getUsername()) .. ".")
    end
    if args.notify and isServer() then
        sendServerCommand(player, "ALCTDC", "invisibleBarricadesResult", { removed = removed })
    end
    return removed
end

-- Called by OnClientCommand in multiplayer, and directly by the client in singleplayer.
function ALCTDC.onClientCommand(module, command, player, args)
    if module ~= "ALCTDC" or not player then return end
    args = args or {}

    if command == "registerCharacter" then
        ALCTDC.ensureRegistered(player)

    elseif command == "applyStartingHouse" then
        applyStartingHouse(player)

    elseif command == "applyCurrentBuilding" then
        if not ALCTDC.canUseAdminAction(player) then
            ALCTDC.warn("Refused admin action from " .. tostring(player:getUsername()) .. ".")
            return
        end
        -- The clicked building if the client sent one, else the player's own.
        local sq = args.x and getCell():getGridSquare(tonumber(args.x) or 0, tonumber(args.y) or 0, tonumber(args.z) or 0) or nil
        local b = sq and sq:getBuilding() or nil
        local buildingDef = b and b:getDef() or nil
        if not buildingDef then
            sq = player:getCurrentSquare()
            buildingDef = player.getCurrentBuildingDef and player:getCurrentBuildingDef() or nil
        end
        if not buildingDef then return end
        ALCTDC.applyToBuilding(player, buildingDef, { giveSupplies = false, square = sq })

    elseif command == "removeInvisibleBarricades" then
        -- notify = sent by the admin menu; without it, the automatic cleanup
        -- after a plank is removed (server side, see ALCTDC_repair.lua).
        if args.notify and not ALCTDC.canUseAdminAction(player) then return end
        return removeInvisibleBarricades(player, args)
    end
end

Events.OnClientCommand.Add(ALCTDC.onClientCommand)

return ALCTDC
