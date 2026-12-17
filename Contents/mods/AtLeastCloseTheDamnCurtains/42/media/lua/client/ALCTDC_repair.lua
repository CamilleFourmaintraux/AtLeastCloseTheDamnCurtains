-- Repairs invisible (zero-plank) barricades left by versions before 1.10.1.

ALCTDC = ALCTDC or {}

-- Removing a plank also clears any empty barricade around the player.
local function wrapUnbarricade()
    local cls = ISUnbarricadeAction
    if not cls or cls.__alctdcWrapped then return end
    cls.__alctdcWrapped = true
    for _, name in ipairs({ "perform", "complete" }) do
        local original = rawget(cls, name)
        if original then
            cls[name] = function(self, ...)
                local result = original(self, ...)
                pcall(function()
                    local chr = self.character
                    local n = ALCTDC.removeEmptyBarricadesAround(chr and chr:getCurrentSquare(), 1)
                    if n > 0 then ALCTDC.log("Removed " .. n .. " invisible barricade(s) after unbarricading.") end
                end)
                return result
            end
        end
    end
end

Events.OnGameBoot.Add(wrapUnbarricade)

-- Debug-only context menu entry to clean the clicked window/door area.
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

local function showMessage(player, msg)
    ALCTDC.log(msg)
    player:setHaloNote(msg, 255, 255, 255, 300)
end

local function onCheckBarricades(player, squares)
    local removed = 0
    for _, sq in ipairs(squares) do
        removed = removed + ALCTDC.removeEmptyBarricadesAround(sq, 1)
    end
    if removed > 0 then
        showMessage(player, getText("UI_ALCTDC_InvisibleBarricadesRemoved", tostring(removed)))
    else
        showMessage(player, getText("UI_ALCTDC_NoInvisibleBarricade"))
    end
end

local function onFillWorldObjectContextMenu(playerNum, context, worldobjects, test)
    if test or not (getDebug and getDebug()) then return end
    local player = getSpecificPlayer(playerNum)
    if not player then return end

    local squares, seen = {}, {}
    for _, o in ipairs(worldobjects) do
        local sq = o.getSquare and o:getSquare() or nil
        if sq and not seen[sq] then
            seen[sq] = true
            table.insert(squares, sq)
        end
    end
    if #squares == 0 or not hasOpeningOrBarricade(squares) then return end

    context:addOption(getText("ContextMenu_ALCTDC_CheckBarricades"), player, onCheckBarricades, squares)
end

Events.OnFillWorldObjectContextMenu.Add(onFillWorldObjectContextMenu)
