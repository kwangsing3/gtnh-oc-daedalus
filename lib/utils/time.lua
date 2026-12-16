local settings = require("core.settings")
local filesystem = require("filesystem")

local time = {}

local function split(string, separator)
    separator = separator or "%s"
    local t = {}
    for str in string.gmatch(string, "([^" .. separator .. "]+)") do
        table.insert(t, str)
    end
    return t
end

function time.realtime()
    local filename = settings.path("timefile")
    local file = filesystem.open(filename, "a") -- touch file
    if file then
        file:close()
        local timestamp = filesystem.lastModified(filename) / 1000
        filesystem.remove(filename)
        return timestamp
    else
        return 0
    end
end

function time.offset(offset, UNIXTime)
    offset = offset or 0
    local offsetTime = UNIXTime + (3600 * offset)
    local timetable = os.date("*t", offsetTime)
    if timetable.min < 10 then
        timetable.min = "0"..timetable.min
    end
    return timetable.hour .. ":" .. timetable.min
end

-- Returns a given number in seconds formatted as Hours Minutes Seconds
function time.format(number)
    if number == 0 then
        return 0
    else
        local hours = math.floor(number / 3600)
        local minutes = math.floor((number - math.floor(number / 3600) * 3600) /
                                       60)
        local seconds = (number % 60)
        if hours > 17000 then
            local years = math.floor(hours / (24 * 365))
            local days = math.floor((hours - (years * 24 * 365)) / 24)
            return (years .. "年 " .. days .. "天")
        elseif hours > 48 then
            local days = math.floor(hours / 24)
            hours = math.floor(hours - days * 24)
            return (days .. "天 " .. hours .. "時 " .. minutes .. "分")
        else
            return (hours .. "時 " .. minutes .. "分 " .. seconds .. "秒")
        end
    end
end

return time
