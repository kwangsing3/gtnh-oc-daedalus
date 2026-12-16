-- 貼在機器輸入倉／輸入匯流排旁的轉運器：讀內容，給機器顯示判斷「卡住」。
-- 只讀不搬：清空輸入倉／輸出倉之後交給另外規劃的巡檢模組（機器人），不在這裡做。
--
-- 為什麼要轉運器：控制器旁轉接器的 gt_machine 元件沒有讀輸入倉內容的方法，
-- OC（GTNH 版）也只有 ME 輸入倉、輸出匯流排、輸出倉的驅動，沒有一般輸入匯流排的。
-- 轉運器貼在輸入匯流排／輸入倉旁，就能用 getAllStacks／getStackInSlot 讀物品、getFluidInTank 讀流體。
--
-- 設定存在 /home/NIDAS/settings/transposers：
--   [轉運器位址] = {machine = 機器名稱（和「主伺服器」設定的機器名稱相同）, input = 輸入倉那一面,
--                  meStocking = true 表示那一面是 ME 庫存型輸入匯流排／輸入倉}
-- 不算「有東西」的：編程電路板（gregtech:gt.integrated_circuit，輸入匯流排最後一格的電路板格也讀得到）；
-- ME 庫存型的會顯示設定的幽靈物品，讀了也不準，所以標成 ME 庫存型的轉運器不讀，當作無法判斷。
-- 一台機器可以有多台轉運器（多個輸入匯流排／輸入倉）。
-- 以上 API 的實際回傳格式（getAllStacks、getFluidInTank）尚待遊戲內 dump 確認，所以讀法都有退路、全部包 pcall。

local component = require("component")
local serialization = require("serialization")

local transposers = {}

local configPath = "/home/NIDAS/settings/transposers"
local config = {}
transposers.config = config

--面的編號照 OC 的 sides：0 下、1 上、2 北、3 南、4 西、5 東。存檔值是數字，畫面顯示中文。
local sideLabels = {[0] = "下", [1] = "上", [2] = "北", [3] = "南", [4] = "西", [5] = "東"}
transposers.sideLabels = sideLabels

function transposers.load()
    local file = io.open(configPath, "r")
    if file then
        local saved = serialization.unserialize(file:read("*a"))
        file:close()
        if type(saved) == "table" then
            for k in pairs(config) do config[k] = nil end
            for address, entry in pairs(saved) do
                if type(entry) == "table" then config[address] = entry end
            end
        end
    end
end

function transposers.save()
    local file = io.open(configPath, "w")
    if file then
        --沒填任何東西的轉運器不存
        local toSave = {}
        for address, entry in pairs(config) do
            if (entry.machine and entry.machine ~= "None" and entry.machine ~= "") or entry.input then
                toSave[address] = entry
            end
        end
        file:write(serialization.serialize(toSave))
        file:close()
    end
end

local function proxy(address)
    local ok, full = pcall(component.get, address)
    if not ok or full == nil then return nil end
    local okProxy, result = pcall(component.proxy, full)
    if okProxy then return result end
    return nil
end

--目前接著的轉運器，依位址排序：{address, entry}；沒設定過的給一筆空設定（不存檔）。
function transposers.list()
    local list = {}
    for address in component.list("transposer", true) do
        config[address] = config[address] or {}
        table.insert(list, {address = address, entry = config[address]})
    end
    table.sort(list, function(a, b) return a.address < b.address end)
    return list
end

--屬於這台機器（依機器名稱）且設定了輸入面的轉運器。
function transposers.forMachine(name)
    local list = {}
    if type(name) ~= "string" then return list end
    for address, entry in pairs(config) do
        if entry.machine == name and entry.input ~= nil then
            table.insert(list, {address = address, entry = entry})
        end
    end
    return list
end

--這一面接的方塊名稱，給設定畫面核對用；讀不到時回傳 nil。
function transposers.inventoryName(address, side)
    local t = proxy(address)
    if t == nil or t.getInventoryName == nil then return nil end
    local ok, name = pcall(t.getInventoryName, side)
    if ok and type(name) == "string" then return name end
    return nil
end

local scanSlotsLimit = 32 -- getAllStacks 不能用時，最多逐格讀這麼多格

--讀一面的內容：{items = {物品表...}, fluids = {流體表...}}；轉運器不在或完全讀不到時回傳 nil, 原因。
function transposers.readSide(address, side)
    local t = proxy(address)
    if t == nil then return nil, "找不到轉運器" end
    local items, fluids, readable = {}, {}, false
    if t.getAllStacks ~= nil then
        local ok, stacks = pcall(t.getAllStacks, side)
        if ok and stacks ~= nil then
            local all = nil
            if type(stacks) == "table" and stacks.getAll == nil then
                all = stacks
            elseif stacks.getAll ~= nil then
                local okAll, result = pcall(stacks.getAll)
                if okAll and type(result) == "table" then all = result end
            end
            if all ~= nil then
                readable = true
                for _, stack in pairs(all) do
                    if type(stack) == "table" and (tonumber(stack.size) or 0) > 0 then table.insert(items, stack) end
                end
            end
        end
    end
    if not readable and t.getInventorySize ~= nil then
        local okSize, size = pcall(t.getInventorySize, side)
        if okSize and type(size) == "number" then
            readable = true
            for slot = 1, math.min(size, scanSlotsLimit) do
                local okStack, stack = pcall(t.getStackInSlot, side, slot)
                if okStack and type(stack) == "table" and (tonumber(stack.size) or 0) > 0 then
                    table.insert(items, stack)
                end
            end
        end
    end
    if t.getFluidInTank ~= nil then
        local ok, tanks = pcall(t.getFluidInTank, side)
        if ok and type(tanks) == "table" then
            readable = true
            for _, tank in pairs(tanks) do
                if type(tank) == "table" and (tonumber(tank.amount) or 0) > 0 then table.insert(fluids, tank) end
            end
        end
    end
    if not readable then return nil, "讀不到這一面" end
    return {items = items, fluids = fluids}
end

--不是材料、不會被消耗的物品（電路板格）
local ignoredItems = {["gregtech:gt.integrated_circuit"] = true}

--這台機器的輸入倉有沒有東西：true／false；沒有設定轉運器、都讀不到或都是 ME 庫存型時回傳 nil。
function transposers.machineHasInput(name)
    local any = nil
    for _, item in ipairs(transposers.forMachine(name)) do
        if not item.entry.meStocking then
            local contents = transposers.readSide(item.address, item.entry.input)
            if contents ~= nil then
                if #contents.fluids > 0 then return true end
                for _, stack in ipairs(contents.items) do
                    if not ignoredItems[tostring(stack.name)] then return true end
                end
                any = false
            end
        end
    end
    return any
end

-- 設定畫面：每台轉運器一列，「位址  機器名稱  輸入面」。
-- x, y：設定頁左上角（同各模組 configure 的 x, y）；top：從第幾列開始畫；maxRows：最多幾列；
-- refresh：改了面之後重畫整個設定頁的函式。
function transposers.configureRows(x, top, page, pageTable, maxRows, refresh)
    local gui = require("lib.graphics.gui")
    local graphics = require("lib.graphics.graphics")
    graphics.context().gpu.setActiveBuffer(page)
    local list = transposers.list()
    graphics.text(3, 2 * top - 1, "轉運器（輸入倉旁）", gui.primaryColor())
    if #list == 0 then
        graphics.text(3, 2 * (top + 1) - 1, "沒有接轉運器", gui.borderColor())
        return
    end
    graphics.text(3, 2 * (top + 1) - 1, "位址      機器名稱          輸入   類型", gui.borderColor())
    local function toggleStocking(address)
        config[address].meStocking = not config[address].meStocking or nil
        transposers.save()
        refresh()
    end
    local function setSide(address, key, side)
        config[address][key] = side
        transposers.save()
        refresh()
    end
    local function chooseSide(address, key, bx, by)
        local choices = {}
        for side = 0, 5 do
            local name = transposers.inventoryName(address, side)
            table.insert(choices, {
                displayName = sideLabels[side] .. " " .. (name or "（無方塊）"),
                value = setSide,
                args = {address, key, side}
            })
        end
        table.insert(choices, {displayName = gui.displayValue("None"), value = setSide, args = {address, key, nil}})
        gui.selectionBox(bx, by, choices)
    end
    for i, item in ipairs(list) do
        local row = top + 1 + i
        if i > maxRows then
            graphics.text(3, 2 * row - 1, "……還有 " .. (#list - i + 1) .. " 台", gui.borderColor())
            break
        end
        local address, entry = item.address, item.entry
        gui.multiAttributeList(x + 3, row - 1, page, pageTable,
            {{name = address:sub(1, 8), attribute = "machine", type = "string", defaultValue = "None"}},
            config, address, 16)
        local inLabel = entry.input and sideLabels[entry.input] or gui.displayValue("None")
        table.insert(pageTable, gui.smallButton(x + 30, row, inLabel, chooseSide, {address, "input", x + 30, row}))
        --ME 庫存型的輸入倉只顯示設定的幽靈物品，不讀
        local kindLabel = entry.meStocking and "ME庫存（不讀）" or "一般"
        table.insert(pageTable, gui.smallButton(x + 37, row, kindLabel, toggleStocking, {address}))
    end
end

transposers.load()

return transposers
