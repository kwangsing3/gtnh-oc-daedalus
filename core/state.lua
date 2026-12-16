--Shared state that one module owns and others only read. The owner calls state.set; everyone else calls
--state.get or the helpers below and must not change what they get back.
--  "knownMachines"  [address] = {name, ...}: the machines the main server knows (owner: server)
--  "serverData"     the main server's last good update() result (owner: core/runtime.lua)
local settings = require("core.settings")

local state = {}
local store = {}

function state.set(key, value)
    store[key] = value
end

function state.get(key)
    return store[key]
end

--Machines the main server knows; read from the saved file when the server is not running here.
function state.knownMachines()
    local machines = store.knownMachines
    if type(machines) == "table" then return machines end
    machines = settings.load("known-machines", {})
    if type(machines) ~= "table" then machines = {} end
    return machines
end

return state
