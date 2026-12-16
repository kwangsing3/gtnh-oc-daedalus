--Name of this computer, used as the source name when reporting to the main server.
--Set on the Daedalus settings page (stored as "hostname" in /home/NIDAS/settings/enabledModules).
--When not set, the first characters of the computer address are used so two computers never share a name.

local hostname = {}

local defaultLength = 8
local current = nil

local function trim(value)
    if type(value) ~= "string" then return nil end
    value = value:match("^%s*(.-)%s*$")
    --"None" is what the text field starts with when nothing was set.
    if value == "" or value == "None" then return nil end
    return value
end

function hostname.default()
    return require("computer").address():sub(1, defaultLength)
end

--Used for a source that does not send a name (older versions): first characters of its modem address.
function hostname.fromAddress(address)
    return tostring(address or "?"):sub(1, defaultLength)
end

function hostname.set(value)
    current = trim(value)
end

function hostname.get()
    return current or hostname.default()
end

return hostname
