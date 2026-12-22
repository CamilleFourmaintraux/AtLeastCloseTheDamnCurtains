-- Repairs invisible (zero-plank) barricades left by versions before 1.10.1.

ALCTDC = ALCTDC or {}

-- Removing a plank also clears any empty barricade around the player (server-side in multiplayer).
local function wrapUnbarricade()
    local cls = ISUnbarricadeAction
    if not cls or cls.__alctdcWrapped then return end
    cls.__alctdcWrapped = true
    for _, name in ipairs({ "perform", "complete" }) do
        local original = rawget(cls, name)
        if original then
            cls[name] = function(self, ...)
                local result = original(self, ...)
                -- In multiplayer the server runs complete() too and cleans up
                -- there; the client does not need to ask for it again.
                if isClient() then return result end
                pcall(function()
                    local chr = self.character
                    local sq = chr and chr:getCurrentSquare()
                    if sq then
                        ALCTDC.request(chr, "removeInvisibleBarricades",
                            { squares = { { sq:getX(), sq:getY(), sq:getZ() } }, radius = 1 })
                    end
                end)
                return result
            end
        end
    end
end

Events.OnGameBoot.Add(wrapUnbarricade)
if Events.OnServerStarted then Events.OnServerStarted.Add(wrapUnbarricade) end
