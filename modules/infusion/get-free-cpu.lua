-- Import section

local components = require("core.components")
local cpus = require("lib.utils.cpus")

--

--A free crafting CPU of the ME component at this address, or nil.
local function exec(address)
    local list = cpus.list(components.proxy(address))
    if list == nil then return nil end
    local found, _, entry = cpus.pickFree(list)
    if found then return entry end
end

return exec
