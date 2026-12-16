-- Import section

local settings = require("core.settings")
local component = require("component")
local serialization = require("serialization")

--

local namespace = {
    recipes = {},
    infusionData = {}
}
local infusion = {}

function namespace.save()
    settings.save("infusion-data", namespace.infusionData)
    settings.save("known-recipes", namespace.recipes)
end

local function load()
    namespace.infusionData = settings.load("infusion-data", namespace.infusionData)
    namespace.recipes = settings.load("known-recipes", namespace.recipes)
end
load()

-- -- Sets up configuration menu for the infusion
-- local configure = require("modules.infusion.configure")(namespace)
-- function infusion.configure(x, y, _, _, _, page)
--     return configure(x, y, page)
-- end

function infusion.configure()
    return {}
end

-- --Sets up the event listeners for the infusion
-- require("modules.infusion.event-listen")(namespace)

local checkAndInfuse = require("modules.infusion.check-and-infuse")(namespace)

-- Finds any pedestal
pcall(
    function()
        namespace.infusionData.transposer = component.transposer
        for i = 0, 5 do
            local inventoryName = namespace.infusionData.transposer.getInventoryName(i)
            if inventoryName == "tile.blockStoneDevice" then
                namespace.infusionData.centerPedestalNumber = i
            elseif inventoryName then
                namespace.infusionData.outputSlotNumber = i
            end
        end
        return
    end
)

function infusion.update()
    -- TODO: support multiple altars, transposers, redstone I/Os, and interfaces
    checkAndInfuse()
end

return infusion
