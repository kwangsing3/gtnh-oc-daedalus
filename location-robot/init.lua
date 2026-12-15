-- Import section

local event = require("event")
local serialization = require("serialization")
local term = require("term")
local component = require("component")
local modem = component.modem

local portNumber = require("configuration.constants").machineAddPort

--

local robotData = {}

local function save()
    local file = io.open("/home/NIDAS/settings/robotData", "w")
    file:write(serialization.serialize(robotData))
    file:close()
end

local function queryLocation()
    print("尚未設定機器人位置。")
    term.write("輸入 X 座標：")
    local x = tonumber(term.read(_, true))
    term.write("輸入 Y 座標：")
    local y = tonumber(term.read(_, true))
    term.write("輸入 Z 座標：")
    local z = tonumber(term.read(_, true))
    robotData.coordinates = {x = x, y = y, z = z}
    save()
end

local function load()
    local file = io.open("/home/NIDAS/settings/robotData", "r")
    if file then
        robotData = serialization.unserialize(file:read("*a"))
        if robotData and robotData.robotLocation then
            local x, y, z = component.navigation.getPosition()
            if x == nil then
                error("機器人超出地圖範圍。")
            end
            if robotData.robotLocation[1] ~= x or robotData.robotLocation[2] ~= y or robotData.robotLocation[3] ~= z then
                robotData.robotLocation = {x, y, z}
                queryLocation()
            end
        end
        file:close()
    else
        local x, y, z = component.navigation.getPosition()
        if x == nil then
            error("機器人超出地圖範圍。")
        end
        robotData.robotLocation = {x, y, z}
        queryLocation()
    end
end
load()
modem.open(portNumber)

local function getWaypointData(label)
    local waypoints = component.navigation.findWaypoints(512)
    local waypoint

    local chancesToBeIt = 0
    local previousChances = 0
    for _, wp in ipairs(waypoints) do
        if wp.redstone > 0 then
            -- Waypoint with a redstone signal
            chancesToBeIt = chancesToBeIt + 1
        end
        if #wp.label > 0 then
            -- Waypoint with a label
            chancesToBeIt = chancesToBeIt + 1
        end
        if wp.label == label then
            -- Waypoint with the correct label
            chancesToBeIt = chancesToBeIt + 2
        end
        if chancesToBeIt > previousChances then
            waypoint = wp
            previousChances = chancesToBeIt
        end
        if previousChances == 4 then
            break
        end
        chancesToBeIt = 0
    end

    if waypoint then
        local waypointData = {
            waypoint.label,
            waypoint.redstone,
            robotData.coordinates.x + waypoint.position[1],
            robotData.coordinates.y + waypoint.position[2],
            robotData.coordinates.z + waypoint.position[3]
        }
        return waypointData
    else
        -- No waypoints within range
        return nil
    end
end

local function sendWaypointData(_, _, senderAddress, port, _, messageName, label)
    if port == portNumber and messageName == "what_is_the_waypoint_data" then
        local unserializedLabel = serialization.unserialize(label)
        print("正在傳送路徑點座標資料：" .. unserializedLabel)
        modem.send(
            senderAddress,
            portNumber,
            "waypoint_data",
            serialization.serialize(getWaypointData(unserializedLabel))
        )
    end
end
event.listen("modem_message", sendWaypointData)
