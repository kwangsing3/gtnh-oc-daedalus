--元件存取層：GT 多方塊機器（適配器貼在控制器上，元件 gt_machine，Computronics 的驅動）。
--模組與 server 讀機器一律經這裡，不直接呼叫 proxy 的方法；方法、回傳與出處見
--.claude/skills/pre-push-check/reference/oc-gtnh-2.9.2.md「gt_machine」「感測資訊格式」。
--
--  gtMachine.read(proxy)        一次讀取 -> 讀值表；沒有感測方法（不是 GT 方塊實體）時 nil, "no interface"
--      {lines, problems, euPerTick, efficiency, active, workAllowed, progress, maxProgress}
--      lines        getSensorInformation() 的字串陣列（非 direct，每次 1 tick，一次讀取只呼叫一次）
--      problems     維修問題數（Problems／问题 那行）
--      euPerTick    目前耗電 EU/t（Currently uses／大概功率，只在 > 0 時有那行，沒有是 0）
--      efficiency   效率 %（編碼字串 GT5U.multiblock.scanner.efficiency，數字就是百分比）
--      active       運轉中：isMachineActive()（direct），沒有時 hasWork()
--      workAllowed  允許運作（isWorkAllowed）
--      progress、maxProgress  配方進度（tick）
--  gtMachine.state(reading)     -> server.entities.states 的 ON／IDLE／OFF／BROKEN（問題數 > 0 一律 BROKEN）
--  gtMachine.coordinates(proxy) -> {x, y, z} 或 nil（getCoordinates()：三個數字；Computronics 設定
--                                  GregtechMachineCoordinates 關掉時什麼都不回）
--錯誤：元件呼叫的錯誤照樣往外丟，由呼叫端 pcall（server/machines.lua 讀失敗時沿用上一次狀態）。
--呼叫方式照舊程式：有些方法用冒號呼叫（模擬物件 server/entities/mocks 是這樣定義的，遊戲內多一個參數不影響）。
local sensor = require("lib.utils.sensor")
local states = require("server.entities.states")

local gtMachine = {}

function gtMachine.read(proxy)
    if type(proxy) ~= "table" or proxy.getSensorInformation == nil then return nil, "no interface" end
    local lines = proxy:getSensorInformation()
    if lines == nil then return nil, "no sensor information" end
    local active
    if proxy.isMachineActive ~= nil then
        active = proxy.isMachineActive() and true or false
    else
        active = proxy:hasWork() and true or false
    end
    return {
        lines = lines,
        problems = sensor.problems(lines),
        euPerTick = sensor.euPerTick(lines),
        efficiency = sensor.efficiency(lines),
        active = active,
        workAllowed = proxy:isWorkAllowed() and true or false,
        progress = proxy.getWorkProgress(),
        maxProgress = proxy.getWorkMaxProgress()
    }
end

function gtMachine.state(reading)
    if reading.problems > 0 then return states.BROKEN end
    if not reading.workAllowed then return states.OFF end
    return reading.active and states.ON or states.IDLE
end

local function validLocation(location)
    if type(location) ~= "table" then return nil end
    local x, y, z = tonumber(location[1] or location.x), tonumber(location[2] or location.y), tonumber(location[3] or location.z)
    if x and y and z then return {x, y, z} end
    return nil
end
gtMachine.validLocation = validLocation

function gtMachine.coordinates(proxy)
    if type(proxy) ~= "table" or proxy.getCoordinates == nil then return nil end
    local a, b, c = proxy.getCoordinates()
    return type(a) == "table" and validLocation(a) or validLocation({a, b, c})
end

return gtMachine
