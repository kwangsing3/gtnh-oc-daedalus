--Shared state that one module owns and others only read. The owner calls state.set; everyone else calls
--state.get or the helpers below and must not change what they get back.
--  "knownMachines"  [address] = {name, ...}: the machines the main server knows (owner: server)
--  "serverData"     the main server's last good update() result (owner: core/runtime.lua)
--  "remoteMachines" [address] = {name, source}: machines the sub-hosts report now (owner: server, main only)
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

--This computer's machines plus the ones sub-hosts report now: [address] = {name, location, source}
--(source = the sub-host's name, nil for this computer's own).
function state.allMachines()
    local all = {}
    for address, machine in pairs(state.knownMachines()) do
        if type(machine) == "table" then all[address] = {name = machine.name, location = machine.location} end
    end
    local remote = store.remoteMachines
    if type(remote) == "table" then
        for address, machine in pairs(remote) do
            if all[address] == nil then all[address] = {name = machine.name, source = machine.source} end
        end
    end
    return all
end

return state
