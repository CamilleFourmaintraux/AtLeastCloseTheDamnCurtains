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
            ALCTDC.log("Door left unbarricaded: it is open and could not be closed.")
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
                    -- addSheet(inside, chr): "inside" means the door's OWN square,
                    -- not the building's inside. Pick the square that has the room
                    -- (sideFlag: true = the room is on the opposite square).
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

    -- HAMMER (equipped in the primary hand, ready to use).
    if cfg.giveHammer then
        local hammer = instanceItem("Base.Hammer")
        if hammer then
            local frac = ALCTDC.DURABILITY_FRACTIONS[cfg.hammerDurability] or 0.25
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
            ALCTDC.log("Gave a hammer (equipped, durability preset " .. tostring(cfg.hammerDurability) .. ").")
        end
    end

    -- Nails: random overrides the fixed amount; amount 0 = give none.
    local nails = cfg.nailsRandom and (ZombRand(9) + 1) or cfg.nailsAmount
    if nails and nails > 0 then
        for _ = 1, nails do giveItem(inv, instanceItem("Base.Nails")) end
        ALCTDC.log("Gave " .. nails .. " nails.")
    end

    -- Planks: same rule.
    local planks = cfg.planksRandom and (ZombRand(3) + 1) or cfg.planksAmount
    if planks and planks > 0 then
        for _ = 1, planks do
            local plank = instanceItem("Base.Plank")
            giveItem(inv, plank)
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
                    if container then container:AddItem(can) else giveItem(inv, can) end
                    given = given + 1
                else
                    ALCTDC.warn("Unknown food item id '" .. tostring(pick) .. "' (skipped).")
                end
            end
            if bag and container then
                giveItem(inv, bag)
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
                ALCTDC.log("Gave weapon: " .. wtype .. " (equipped).")
            else
                ALCTDC.warn("Unknown weapon item id '" .. tostring(wtype) .. "' (skipped).")
            end
        end
    end

    -- Small extras.
    if cfg.givePencil then
        local pencil = instanceItem("Base.Pencil")
        if pencil then giveItem(inv, pencil); ALCTDC.log("Gave a pencil.")
        else ALCTDC.warn("Unknown item id 'Base.Pencil' (skipped).") end
    end
    if cfg.giveWatch then
        local watch = instanceItem("Base.WristWatch_Right_DigitalBlack")
        if watch then giveItem(inv, watch); ALCTDC.log("Gave a watch.")
        else ALCTDC.warn("Unknown item id 'Base.WristWatch_Right_DigitalBlack' (skipped).") end
    end
    if cfg.giveFlashlight then
        local torch = instanceItem("Base.HandTorch")
        if torch then giveItem(inv, torch); ALCTDC.log("Gave a flashlight.")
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
function ALCTDC.turnOnLights(player, buildingDef, sq)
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

-- ============================ MAIN APPLY ===================================

-- Supplies are only given when opts.giveSupplies is set (spawn, not the admin re-run).
function ALCTDC.applyToBuilding(player, buildingDef, opts)
    if not player or not buildingDef then return end
    opts = opts or {}
    local cfg = ALCTDC.getConfig()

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

    -- TEMPORARY diagnostics for the long-standing "south/east doors get nothing"
    -- bug: list every door around the building, including the ones the normal
    -- scan above did not pick, with the values that decide what happens to it.
    if ALCTDC.DEBUG_DOORS and cell then
        local listed = {}
        local function sqInfo(q)
            if not q then return "nil" end
            local b = q:getBuilding()
            return q:getX() .. "," .. q:getY() .. ",room=" .. tostring(q:getRoom() ~= nil)
                .. ",mine=" .. tostring(b ~= nil and b:getDef() == myBuildingDef)
        end
        for i = 0, rooms:size() - 1 do
            local isoRoom = rooms:get(i) and rooms:get(i):getIsoRoom()
            local squares = isoRoom and isoRoom:getSquares()
            for s2 = 0, (squares and squares:size() or 0) - 1 do
                local sq = squares:get(s2)
                for dx = -1, 1 do
                    for dy = -1, 1 do
                        local q = cell:getGridSquare(sq:getX() + dx, sq:getY() + dy, sq:getZ())
                        local objs = q and q:getObjects()
                        for k = 0, (objs and objs:size() or 0) - 1 do
                            local o = objs:get(k)
                            if instanceof(o, "IsoDoor") and not listed[o] then
                                listed[o] = true
                                pcall(function()
                                local opp = o.getOppositeSquare and o:getOppositeSquare() or nil
                                ALCTDC.log(string.format(
                                    "DOOR z=%d north=%s scanned=%s belongs=%s exterior=%s open=%s barricaded=%s curtainOK=%s sq=[%s] opp=[%s] sprite=%s",
                                    q:getZ(), tostring(o:isNorth()), tostring(seen[o] == true),
                                    tostring(belongsToMyBuilding(o)), tostring(o:isExterior()) .. "/" .. tostring(ALCTDC.opensToOutside(o)),
                                    tostring(o:IsOpen()), tostring(o:isBarricaded()),
                                    tostring(o.canAddCurtain and o:canAddCurtain()),
                                    sqInfo(o:getSquare()), sqInfo(opp),
                                    tostring(o:getSprite() and o:getSprite():getName())))
                                end)
                            end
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
        local did = ALCTDC.processDoor(d, player, cfg)
        if did then changed = changed + 1 end
        if ALCTDC.DEBUG_DOORS then
            pcall(function()
                ALCTDC.log(string.format("DOOR at %d,%d north=%s -> changed=%s barricaded=%s curtain=%s",
                    d:getSquare():getX(), d:getSquare():getY(), tostring(d:isNorth()), tostring(did),
                    tostring(d:isBarricaded()), tostring(d:HasCurtains() ~= nil)))
            end)
        end
    end

    if cfg.turnOnLight then
        ALCTDC.turnOnLights(player, buildingDef, opts.square)
    end

    -- TV/radio state only reaches other players when a CLIENT changes it
    -- (DeviceData sends its packet from the client side only), so on a server
    -- we ask the player's client to do it, as vanilla's radio action does.
    if isServer() then
        local tsq = opts.square or player:getCurrentSquare()
        sendServerCommand(player, "ALCTDC", "configureDevices",
            tsq and { x = tsq:getX(), y = tsq:getY(), z = tsq:getZ() } or {})
    else
        ALCTDC.configureDevices(player, buildingDef, cfg)
    end

    if opts.giveSupplies then ALCTDC.giveSupplies(player, cfg) end

    ALCTDC.log("Done. " .. changed .. " object(s) modified.")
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
            ALCTDC.log("Removed " .. n .. " zombie(s) from the respawn building.")
        end
        if md.ALCTDC_skipSetup then
            ALCTDC.log("Character #" .. md.ALCTDC_charIndex .. " excluded by sandbox setting; skipping setup.")
        else
            ALCTDC.applyToBuilding(player, buildingDef, { giveSupplies = true })
            ALCTDC.log("Starting-house setup done.")
        end
    else
        -- The client only asks once IT sees the player in a streamed-in
        -- building, so the server not seeing one usually means the position
        -- has not caught up yet (e.g. right after a spawn-selector teleport).
        -- Ask the client to try again a few times before giving up.
        md.ALCTDC_retries = (md.ALCTDC_retries or 0) + 1
        if isServer() and md.ALCTDC_retries <= ALCTDC.MAX_START_RETRIES then
            ALCTDC.log("Spawn: server does not see the player in a building yet; retry " .. md.ALCTDC_retries .. ".")
            sendServerCommand(player, "ALCTDC", "retryStart", {})
            return
        end
        ALCTDC.log("Spawn: player not inside a building; nothing to do.")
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
        ALCTDC.log("Manual building setup done.")

    elseif command == "removeInvisibleBarricades" then
        return removeInvisibleBarricades(player, args)
    end
end

Events.OnClientCommand.Add(ALCTDC.onClientCommand)

return ALCTDC
