--元件存取層：淨水廠主控與八級淨水單元（適配器貼在控制器上，元件 gt_machine）。
--方法、回傳與出處見 .claude/skills/pre-push-check/reference/oc-gtnh-2.9.2.md「淨水廠」；
--感測資訊的鍵照 GT5U 5.09.54.277 原始碼（multi/purification/ 的 getInfoData），還沒在遊戲內 dump。
--
--  purification.identify(proxy)   -> "plant"，或 "unit", 級數 1～8；不是淨水廠的機器 nil
--  purification.isPurification(lines) 感測資訊是不是淨水廠的主控或單元（機器面板略過它們用）
--  purification.status(proxy)     -> {allowed, active, progress, max}（isWorkAllowed、hasWork、
--                                    getWorkProgress、getWorkMaxProgress，都是 direct，不花 tick）
--  purification.setAllowed(proxy, on)  setWorkAllowed，下一 tick 才生效
--  purification.read(proxy)       -> parse(getSensorInformation())（非 direct，1 tick）
--  purification.coordinates(proxy) -> {x, y, z} 或 nil
--  purification.parse(lines)      -> 下面的讀值表，找不到的欄位是 nil
--      linkedAt      連到的主控座標 {x, y, z}
--      chance        即時成功率 %（只在週期中有這行）
--      parallel      實際並聯（週期結束會被重設成 1，只有運轉中的讀值有意義）
--      consumed      T3 本輪已吃的 PAC（L）
--      ph            T4 pH
--      temperature、cycles              T5 溫度（K）、完成的加熱循環
--      lensSwaps、lensRequested、lensTooEarly  T6 換片次數、要求的鏡片（只比較有沒有變）、太早拿走
--      signal、multiplier、inserted、bits      T7 控制訊號（整數）、倍率、已放流體 {{amount, label}}、
--                                              四行狀態 {true／false／nil}（文字跟伺服器語言，認不得是 nil）
--      history、found                   T8 已放觸媒 {"up", ...}（照顏色碼認）、組合找到了沒
--編碼行的格式是「翻譯鍵\\參數\\參數」，參數可帶 § 顏色碼。一律依翻譯鍵找行，不用行號。
--元件呼叫的錯誤照樣往外丟，由呼叫端 pcall。
local sensor = require("lib.utils.sensor")

local purification = {}

--getName() 是 metaName，例如 multimachine.purificationunitclarifier（LoaderMetaTileEntities.java）
local unitNames = {
    "purificationunitclarifier", "purificationunitozonation", "purificationunitflocculator",
    "purificationunitphadjustment", "purificationunitplasmaheater", "purificationunituvtreatment",
    "purificationunitdegasifier", "purificationunitextractor"
}

function purification.identify(proxy)
    if type(proxy) ~= "table" or proxy.getName == nil then return nil end
    local name = proxy.getName()
    if type(name) ~= "string" then return nil end
    name = name:lower()
    if name:find("purificationplant", 1, true) then return "plant" end
    for tier, key in ipairs(unitNames) do
        if name:find(key, 1, true) then return "unit", tier end
    end
    return nil
end

function purification.isPurification(lines)
    return sensor.find(lines, {"infodata.purification_unit_base.", "infodata.purification_plant."}) ~= nil
end

function purification.status(proxy)
    local allowed = proxy.isWorkAllowed()
    if type(allowed) ~= "boolean" then error("isWorkAllowed 沒有回傳開關狀態", 0) end
    return {
        allowed = allowed,
        active = proxy.hasWork() and true or false,
        progress = tonumber((proxy.getWorkProgress())) or 0,
        max = tonumber((proxy.getWorkMaxProgress())) or 0
    }
end

function purification.setAllowed(proxy, on)
    proxy.setWorkAllowed(on and true or false)
end

--一行編碼字串裡 key 後面的參數（保留顏色碼）；不是這一行回傳 nil
local function arguments(raw, key)
    raw = tostring(raw or "")
    local _, last = raw:find(key, 1, true)
    if last == nil then return nil end
    return sensor.splitBackslash(raw:sub(last + 1))
end

local function field(lines, key)
    for _, raw in ipairs(lines) do
        local args = arguments(raw, key)
        if args then return args end
    end
    return nil
end

local function number(text)
    if text == nil then return nil end
    local plain = sensor.strip(text):gsub(",", "")
    return tonumber(plain:match("%-?%d+%.?%d*[eE]%-?%d+") or plain:match("%-?%d+%.?%d*"))
end

local function numberField(lines, key, index)
    local args = field(lines, key)
    return args and number(args[index or 1]) or nil
end

--觸媒依顏色碼認（getQuarkColor），不吃伺服器語言
local quarkColors = {["9"] = "up", d = "down", e = "strange", a = "charm", b = "bottom", c = "top"}

function purification.parse(lines)
    local reading = {}
    if type(lines) ~= "table" then return reading end
    local base, unit = "GT5U.infodata.", "GT5U.infodata.purification_unit_"
    local linked = field(lines, unit .. "base.linked_at")
    if linked then
        local x, y, z = number(linked[1]), number(linked[2]), number(linked[3])
        if x and y and z then reading.linkedAt = {x, y, z} end
    end
    reading.chance = numberField(lines, unit .. "base.success_chance")
    reading.parallel = numberField(lines, base .. "parallel.current")
    reading.consumed = numberField(lines, unit .. "flocculation.consumed", 2)
    reading.ph = numberField(lines, unit .. "ph_adjustment.ph")
    reading.temperature = numberField(lines, unit .. "plasma_heater.temperature")
    reading.cycles = numberField(lines, unit .. "plasma_heater.heating_cycles")
    reading.lensSwaps = numberField(lines, unit .. "uv_treatment.lens_swaps")
    local lens = field(lines, unit .. "uv_treatment.lens_requested")
    reading.lensRequested = lens and sensor.strip(lens[1]) or nil
    reading.lensTooEarly = field(lines, unit .. "uv_treatment.removed_too_early") ~= nil

    local signal = field(lines, unit .. "degasser.control_signal")
    if signal then
        reading.signal = tonumber(sensor.strip(signal[1]):match("[01]+") or "", 2)
        reading.multiplier = numberField(lines, unit .. "degasser.output_multiplier")
        reading.inserted, reading.bits = {}, {}
        for _, raw in ipairs(lines) do
            local args = arguments(raw, unit .. "degasser.fluid_inserted")
            if args then
                table.insert(reading.inserted, {amount = number(args[1]) or 0, label = sensor.strip(args[2])})
            end
        end
        --最後四行依序是值 1、2、4、8 四位的狀態
        for i = 1, 4 do
            local text = sensor.strip(lines[#lines - 4 + i]):upper()
            if text:find("NOT OK", 1, true) then
                reading.bits[i] = false
            elseif text:find("OK", 1, true) then
                reading.bits[i] = true
            end
        end
    end

    local quark = field(lines, base .. "pubp.quark_combination")
    if quark then
        local color = tostring(quark[1] or ""):match("§(%x)")
        reading.found = color == "a" or sensor.strip(quark[1]):lower():find("yes", 1, true) ~= nil
        reading.history = {}
        for _, raw in ipairs(lines) do
            local args = arguments(raw, base .. "pubp.catalyst_entry")
            if args then
                local code = tostring(args[2] or ""):match("§(%x)")
                table.insert(reading.history, quarkColors[code or ""] or "?")
            end
        end
    end
    return reading
end

function purification.read(proxy)
    local lines = proxy.getSensorInformation()
    if type(lines) ~= "table" then error("讀不到感測資訊", 0) end
    return purification.parse(lines)
end

function purification.coordinates(proxy)
    return require("lib.components.gtMachine").coordinates(proxy)
end

return purification
