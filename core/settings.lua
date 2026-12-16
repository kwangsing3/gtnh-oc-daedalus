--Saved settings and data under /home/NIDAS/settings, one file per name, as serialization.serialize text.
--File names and formats are the same as before core/ existed, so saved settings carry over.
--Reading or writing never stops the program: a missing or broken file gives the default, a failed write
--returns false and the reason.
--  settings.load(name, default)   the saved value, or default
--  settings.save(name, value)     true, or false and the reason
--  settings.loadText(name)        the file's text, or nil (files that are not serialized tables)
--  settings.saveText(name, text)  true, or false and the reason
--  settings.path(name)            full path, for code that needs the file itself
local serialization = require("serialization")
local filesystem = require("filesystem")

local settings = {}

settings.dir = "/home/NIDAS/settings"

function settings.path(name)
    return settings.dir .. "/" .. name
end

function settings.loadText(name)
    local ok, text = pcall(function()
        local file = io.open(settings.path(name), "r")
        if not file then return nil end
        local content = file:read("*a")
        file:close()
        return content
    end)
    if ok then return text end
    return nil
end

function settings.saveText(name, text)
    local ok, message = pcall(function()
        if not filesystem.exists(settings.dir) then filesystem.makeDirectory(settings.dir) end
        local file, reason = io.open(settings.path(name), "w")
        if not file then error(reason or "無法開啟", 0) end
        file:write(text)
        file:close()
    end)
    if ok then return true end
    return false, tostring(message)
end

function settings.load(name, default)
    local text = settings.loadText(name)
    if text == nil or text == "" then return default end
    local ok, value = pcall(serialization.unserialize, text)
    if ok and value ~= nil then return value end
    return default
end

function settings.save(name, value)
    local ok, text = pcall(serialization.serialize, value)
    if not ok then return false, tostring(text) end
    return settings.saveText(name, text)
end

return settings
