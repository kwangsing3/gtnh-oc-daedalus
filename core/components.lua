--Component proxies by (partial) address, without the main server: missing or unreadable gives nil instead
--of an error. On OCEmu, a mock module path (e.g. "server.entities.mocks.mock-matrix") stands in for a
--missing component. Modules on the new interface use ctx:component(address[, mock]).
local component = require("component")

local components = {}

function components.proxy(address, mock)
    if type(address) ~= "string" or address == "" then return nil end
    local ok, full = pcall(component.get, address)
    if ok and full then
        local okProxy, proxy = pcall(component.proxy, full)
        if okProxy and proxy then return proxy end
    end
    if mock and component.list("ocemu", true)() then
        local okMock, mockModule = pcall(require, mock)
        if okMock and mockModule and mockModule.getMock then return mockModule:getMock(address) end
    end
    return nil
end

return components
