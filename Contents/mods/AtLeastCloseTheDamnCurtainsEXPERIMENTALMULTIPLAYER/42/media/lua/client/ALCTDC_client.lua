-- =============================================================================
-- ALCTDC_client.lua   (CLIENT)
-- =============================================================================
-- The client decides WHEN to act and asks the server to do the work (see
-- ALCTDC.request in ALCTDC_shared.lua). It never changes the world itself.
-- =============================================================================

ALCTDC = ALCTDC or {}

-- ============================ STREAM DETECTION =============================
-- The building is ready when every room has streamed in and the square count
-- held steady for STREAM_STABLE_MS (works with spawn-selector mods).

ALCTDC.STREAM_STABLE_MS = 1200
ALCTDC.STREAM_TIMEOUT_MS = 20000
ALCTDC.streamState = ALCTDC.streamState or {}

function ALCTDC.isBuildingStreamedIn(player)
    local buildingDef = player.getCurrentBuildingDef and player:getCurrentBuildingDef() or nil
    if buildingDef == nil then return false end

    local rooms = buildingDef:getRooms()
    if rooms == nil or rooms:size() == 0 then return false end

    local totalSquares = 0
    for i = 0, rooms:size() - 1 do
        local roomDef = rooms:get(i)
        local isoRoom = roomDef and roomDef:getIsoRoom()
        if isoRoom == nil then return false end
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
    if (getTimestampMs() - state.stableSince) >= ALCTDC.STREAM_STABLE_MS then return true end
    if (getTimestampMs() - state.firstCheck) > ALCTDC.STREAM_TIMEOUT_MS then
        ALCTDC.log("Streaming wait timed out; proceeding anyway.")
        return true
    end
    return false
end

-- ============================ AUTOMATIC SPAWN TRIGGER ======================

-- Requests already sent this session, per player object (a respawn is a new object).
local registerSent, applySent, retryAt = {}, {}, {}

ALCTDC.RETRY_DELAY_MS = 2000

-- Spawn Selector (Workshop 3772052709) first parks a new character on a
-- fixed staging square while its map is open, then teleports them. Never
-- treat the staging spot as the starting house.
function ALCTDC.waitingForSpawnSelector(player)
    local SS = SpawnSelector
    if not (SS and SS.STAGING_X and SS.STAGING_Y) then return false end
    if player:getModData().SpawnSelectorComplete then return false end
    return math.floor(player:getX()) == SS.STAGING_X and math.floor(player:getY()) == SS.STAGING_Y
end

-- The server did not see us in a building yet: allow one more request later.
function ALCTDC.retryStart(player)
    applySent[player] = nil
    retryAt[player] = getTimestampMs() + ALCTDC.RETRY_DELAY_MS
end

function ALCTDC.tick(player)
    if not player then return end
    local md = player:getModData()

    if md.ALCTDC_charIndex == nil and not registerSent[player] then
        registerSent[player] = true
        ALCTDC.request(player, "registerCharacter")
    end

    if md.ALCTDC_done or applySent[player] then return end
    if retryAt[player] and getTimestampMs() < retryAt[player] then return end
    if ALCTDC.waitingForSpawnSelector(player) then return end
    if not ALCTDC.isBuildingStreamedIn(player) then return end

    applySent[player] = true
    ALCTDC.streamState[player:getPlayerNum()] = nil
    ALCTDC.request(player, "applyStartingHouse")
end

Events.OnPlayerUpdate.Add(ALCTDC.tick)

-- ============================ MESSAGES =====================================

local function showMessage(player, msg, r, g, b)
    player:setHaloNote(msg, r or 255, g or 255, b or 255, 300)
end

local function showBarricadeResult(player, removed)
    if removed > 0 then
        showMessage(player, getText("UI_ALCTDC_InvisibleBarricadesRemoved", tostring(removed)))
    else
        showMessage(player, getText("UI_ALCTDC_NoInvisibleBarricade"))
    end
end

-- Multiplayer: the server reports how many invisible barricades it removed.
local function onServerCommand(module, command, args)
    if module ~= "ALCTDC" then return end
    if command == "retryStart" then
        local player = getSpecificPlayer(0)
        if player then ALCTDC.retryStart(player) end
    elseif command == "configureDevices" then
        local player = getSpecificPlayer(0)
        local sq = args and args.x and getCell():getGridSquare(args.x, args.y, args.z) or nil
        local b = sq and sq:getBuilding() or nil
        local buildingDef = b and b:getDef()
            or (player and player.getCurrentBuildingDef and player:getCurrentBuildingDef()) or nil
        if player and buildingDef then ALCTDC.configureDevices(player, buildingDef,
            ALCTDC.getConfigFor(player, { admin = args and args.admin == true })) end
    elseif command == "traitShout" then
        -- Oblivious arrival shout (the server already made the noise).
        local player = getSpecificPlayer(0)
        if player and args and args.key then player:SayShout(getText(args.key)) end
    elseif command == "invisibleBarricadesResult" then
        local player = getSpecificPlayer(0)
        if player then showBarricadeResult(player, tonumber(args and args.removed) or 0) end
    end
end

Events.OnServerCommand.Add(onServerCommand)

-- ============================ DEBUG / ADMIN CONTEXT MENU ===================

local function onRunOnBuilding(player, sq)
    ALCTDC.request(player, "applyCurrentBuilding", { x = sq:getX(), y = sq:getY(), z = sq:getZ() })
end

local function hasOpeningOrBarricade(squares)
    local cell = getCell()
    for _, sq in ipairs(squares) do
        for dx = -1, 1 do
            for dy = -1, 1 do
                local s = cell:getGridSquare(sq:getX() + dx, sq:getY() + dy, sq:getZ())
                local objects = s and s:getObjects()
                if objects then
                    for i = 0, objects:size() - 1 do
                        local o = objects:get(i)
                        if instanceof(o, "IsoWindow") or instanceof(o, "IsoDoor") or instanceof(o, "IsoBarricade") then
                            return true
                        end
                    end
                end
            end
        end
    end
    return false
end

local function onCheckBarricades(player, squares)
    local coords = {}
    for _, sq in ipairs(squares) do
        table.insert(coords, { sq:getX(), sq:getY(), sq:getZ() })
    end
    local removed = ALCTDC.request(player, "removeInvisibleBarricades",
        { squares = coords, radius = 1, notify = true })
    -- Singleplayer gets the count back directly; multiplayer answers via onServerCommand.
    if removed ~= nil then showBarricadeResult(player, removed) end
end

-- Everything admin-only lives in one "[ALCTDC] Debug" submenu, shown only
-- when at least one of its entries applies.
local function onFillWorldObjectContextMenu(playerNum, context, worldobjects, test)
    if test then return end
    local player = getSpecificPlayer(playerNum)
    if not ALCTDC.canUseAdminAction(player) then return end

    local squares, seen = {}, {}
    for _, o in ipairs(worldobjects) do
        local sq = o.getSquare and o:getSquare() or nil
        if sq and not seen[sq] then
            seen[sq] = true
            table.insert(squares, sq)
        end
    end

    -- Target building: the clicked one, else the one the player stands in.
    local target = nil
    for _, sq in ipairs(squares) do
        if sq:getBuilding() then target = sq; break end
    end
    if not target then
        local psq = player:getCurrentSquare()
        if psq and psq:getBuilding() then target = psq end
    end
    local canClean = #squares > 0 and hasOpeningOrBarricade(squares)
    if not target and not canClean then return end

    local menu = ISContextMenu:getNew(context)
    context:addSubMenu(context:addOption(getText("ContextMenu_ALCTDC_Debug")), menu)
    if target then
        menu:addOption(getText("ContextMenu_ALCTDC_RunHere"), player, onRunOnBuilding, target)
    end
    if canClean then
        menu:addOption(getText("ContextMenu_ALCTDC_CheckBarricades"), player, onCheckBarricades, squares)
    end
end

Events.OnFillWorldObjectContextMenu.Add(onFillWorldObjectContextMenu)

return ALCTDC
